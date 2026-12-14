#import "unarchive.h"

#include "archive.h"
#include "archive_entry.h"

#include <stdlib.h>
#include <sys/stat.h>

// Lexically normalize `path` on top of `base` components: empty and
// "." components are dropped, ".." pops one component. Returns nil
// and sets *escapes when a ".." would climb above the base. This is
// deliberately pure text manipulation with no filesystem access:
// stringByStandardizingPath resolves symlinks and strips a leading
// "/private" only for paths that already exist, so comparing a
// standardized extraction root (which exists, e.g.
// /private/var/.../tmp -> /var/.../tmp) against standardized entry
// paths (which do not exist yet, so they keep /private) made every
// entry look like it escaped the root and got skipped, leaving no
// Payload directory behind at all.
static NSArray<NSString*>*
normalizedComponents(NSArray<NSString*>* base, NSString* path, BOOL* escapes)
{
    NSMutableArray<NSString*>* components = [base mutableCopy];
    for (NSString* component in [path componentsSeparatedByString:@"/"]) {
        if (component.length == 0 || [component isEqualToString:@"."]) {
            continue;
        }
        if ([component isEqualToString:@".."]) {
            if (components.count == 0) {
                *escapes = YES;
                return nil;
            }
            [components removeLastObject];
        } else {
            [components addObject:component];
        }
    }
    *escapes = NO;
    return components;
}

static NSString*
pathFromComponents(NSString* root, NSArray<NSString*>* components)
{
    if (components.count == 0) {
        return root;
    }
    return [root stringByAppendingPathComponent:
        [components componentsJoinedByString:@"/"]];
}

static BOOL
componentsHavePrefix(NSArray<NSString*>* components, NSArray<NSString*>* prefix)
{
    if (components.count < prefix.count) {
        return NO;
    }
    for (NSUInteger i = 0; i < prefix.count; i++) {
        if (![[components objectAtIndex:i] isEqualToString:[prefix objectAtIndex:i]]) {
            return NO;
        }
    }
    return YES;
}

// The normalized candidate path is inside the root by construction,
// but an ancestor component that already exists on disk could be a
// symlink (planted by an earlier entry or left over in the
// extraction directory) pointing outside. Resolve the deepest
// existing ancestor with realpath -- both sides go through
// realpath, so /private spelling agrees -- and require it to stay
// inside. A dangling symlink ancestor fails realpath and is
// refused. Components below the ancestor do not exist yet, so they
// cannot be links.
static BOOL
existingAncestorIsInside(NSString* candidate, NSString* canonicalRoot, NSString* rootPrefix)
{
    NSString* ancestor = candidate;
    struct stat st;
    while (lstat(ancestor.fileSystemRepresentation, &st) != 0) {
        NSString* parent = ancestor.stringByDeletingLastPathComponent;
        if (parent.length == 0 || [parent isEqualToString:ancestor]) {
            return NO;
        }
        ancestor = parent;
    }
    char* resolved = realpath(ancestor.fileSystemRepresentation, NULL);
    if (resolved == NULL) {
        return NO;
    }
    NSString* resolvedPath = [NSString stringWithUTF8String:resolved];
    free(resolved);
    return [resolvedPath isEqualToString:canonicalRoot]
        || [resolvedPath hasPrefix:rootPrefix];
}

static int
copy_data(struct archive *ar, struct archive *aw, NSProgress *progress)
{
  int r;
  const void *buff;
  size_t size;
  la_int64_t offset;

  for (;;) {
    r = archive_read_data_block(ar, &buff, &size, &offset);
    if (r == ARCHIVE_EOF)
      return (ARCHIVE_OK);
    if (r < ARCHIVE_OK)
      return (r);
    r = archive_write_data_block(aw, buff, size, offset);
    if (r < ARCHIVE_OK) {
      fprintf(stderr, "%s\n", archive_error_string(aw));
      return (r);
    }
    progress.completedUnitCount += size;
  }
}

int extract(NSString* fileToExtract, NSString* extractionPath, NSProgress* progress)
{
    struct archive *a;
    struct archive *ext;
    struct archive_entry *entry;
    int flags;
    int r;

    /* Select which attributes we want to restore. */
    flags = ARCHIVE_EXTRACT_TIME;
    flags |= ARCHIVE_EXTRACT_PERM;
    flags |= ARCHIVE_EXTRACT_ACL;
    flags |= ARCHIVE_EXTRACT_FFLAGS;

    // Calculate decompressed size
    a = archive_read_new();
    archive_read_support_format_all(a);
    archive_read_support_filter_all(a);
    if ((r = archive_read_open_filename(a, fileToExtract.fileSystemRepresentation, 10240))) {
        archive_read_free(a);
        return 1;
    }
    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(a));
        if (r < ARCHIVE_WARN) {
            archive_read_close(a);
            archive_read_free(a);
            return 1;
        }
        progress.totalUnitCount += archive_entry_size(entry);
    }
    archive_read_close(a);
    archive_read_free(a);

    // Re-open the archive and extract
    a = archive_read_new();
    archive_read_support_format_all(a);
    archive_read_support_filter_all(a);
    if ((r = archive_read_open_filename(a, fileToExtract.fileSystemRepresentation, 10240))) {
        archive_read_free(a);
        return 1;
    }
    ext = archive_write_disk_new();
    archive_write_disk_set_options(ext, flags);
    archive_write_disk_set_standard_lookup(ext);

    // Canonicalize the extraction root once with realpath. The root
    // is created first so realpath can resolve it; entry paths are
    // then built under this spelling, which names the same directory
    // the caller passed in however it was spelled (/var vs
    // /private/var).
    [[NSFileManager defaultManager] createDirectoryAtPath:extractionPath
        withIntermediateDirectories:YES attributes:nil error:nil];
    char* resolvedRoot = realpath(extractionPath.fileSystemRepresentation, NULL);
    if (resolvedRoot == NULL) {
        archive_read_close(a);
        archive_read_free(a);
        archive_write_close(ext);
        archive_write_free(ext);
        return 1;
    }
    NSString* canonicalExtractionPath = [NSString stringWithUTF8String:resolvedRoot];
    free(resolvedRoot);
    NSString* extractionPrefix = [canonicalExtractionPath isEqualToString:@"/"]
        ? @"/" : [canonicalExtractionPath stringByAppendingString:@"/"];
    BOOL rootEscapes = NO;
    NSArray<NSString*>* rootComponents = normalizedComponents(@[], canonicalExtractionPath, &rootEscapes);
    // The caller's spelling of the root, for recognizing absolute
    // link targets that name the extraction directory through the
    // other /private spelling.
    NSArray<NSString*>* extractionPathComponents = normalizedComponents(@[], extractionPath, &rootEscapes);
    if (extractionPathComponents == nil) {
        extractionPathComponents = rootComponents;
    }
    int result = 0;

    while ((r = archive_read_next_header(a, &entry)) != ARCHIVE_EOF) {
        if (r == ARCHIVE_EOF)
            break;
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(a));
        if (r < ARCHIVE_WARN) {
            result = 1;
            break;
        }

        const char* entryPathname = archive_entry_pathname(entry);
        if (entryPathname == NULL) {
            result = 1;
            break;
        }
        NSString* currentFile = [NSString stringWithUTF8String:entryPathname];
        if (currentFile == nil) {
            fprintf(stderr, "skipping entry with non-UTF-8 name: %s\n", entryPathname);
            continue;
        }

        // Path traversal guard: every entry must land inside the
        // extraction directory. The entry name is normalized
        // lexically (see normalizedComponents) and the output path
        // is rebuilt from the normalized components under the
        // canonical root, so "." / ".." / leading "/" in an entry
        // name can never reach the filesystem as-is; an entry whose
        // ".." climbs above the root is skipped, as are link
        // entries whose target resolves outside and special files
        // (devices, fifos, sockets) that have no place in an IPA.
        // Skipping is safe here: archive_read_next_header discards
        // the skipped entry's data on the next iteration.
        BOOL escapes = NO;
        NSArray<NSString*>* entryComponents = normalizedComponents(@[], currentFile, &escapes);
        if (escapes) {
            fprintf(stderr, "skipping entry outside extraction path: %s\n", entryPathname);
            continue;
        }
        if (entryComponents.count == 0) {
            // The extraction root itself ("." / "./" entry); there
            // is nothing to write.
            continue;
        }
        NSString* fullOutputPath = pathFromComponents(canonicalExtractionPath, entryComponents);
        if (!existingAncestorIsInside(fullOutputPath, canonicalExtractionPath, extractionPrefix)) {
            fprintf(stderr, "skipping entry through link outside extraction path: %s\n", entryPathname);
            continue;
        }
        __LA_MODE_T fileType = archive_entry_filetype(entry);
        if (fileType != AE_IFREG && fileType != AE_IFDIR && fileType != AE_IFLNK) {
            fprintf(stderr, "skipping special file entry: %s\n", entryPathname);
            continue;
        }
        const char* symlinkTarget = archive_entry_symlink(entry);
        const char* hardlinkTarget = archive_entry_hardlink(entry);
        NSString* resolvedHardlink = nil;
        if (hardlinkTarget != NULL) {
            // Hardlink targets name another entry in the archive,
            // i.e. they are relative to the extraction root.
            NSString* target = [NSString stringWithUTF8String:hardlinkTarget];
            BOOL targetEscapes = NO;
            NSArray<NSString*>* targetComponents = target.length == 0 ? nil
                : normalizedComponents(@[], target, &targetEscapes);
            if (targetComponents == nil || targetComponents.count == 0 || targetEscapes) {
                fprintf(stderr, "skipping link entry pointing outside extraction path: %s\n", entryPathname);
                continue;
            }
            resolvedHardlink = pathFromComponents(canonicalExtractionPath, targetComponents);
        } else if (symlinkTarget != NULL) {
            NSString* target = [NSString stringWithUTF8String:symlinkTarget];
            BOOL targetEscapes = NO;
            NSArray<NSString*>* targetComponents = nil;
            BOOL targetInside = NO;
            if (target.length > 0 && target.isAbsolutePath) {
                targetComponents = normalizedComponents(@[], target, &targetEscapes);
                targetInside = targetComponents != nil && !targetEscapes
                    && (componentsHavePrefix(targetComponents, rootComponents)
                        || componentsHavePrefix(targetComponents, extractionPathComponents));
            } else if (target.length > 0) {
                // Symlink targets are relative to the link's
                // directory, expressed here as root-relative
                // components so an escaping ".." is caught.
                NSArray<NSString*>* parentComponents =
                    [entryComponents subarrayWithRange:NSMakeRange(0, entryComponents.count - 1)];
                targetComponents = normalizedComponents(parentComponents, target, &targetEscapes);
                targetInside = targetComponents != nil && !targetEscapes;
            }
            if (!targetInside) {
                fprintf(stderr, "skipping link entry pointing outside extraction path: %s\n", entryPathname);
                continue;
            }
        }

        //printf("extracting %@ to %@\n", currentFile, fullOutputPath);
        archive_entry_set_pathname(entry, fullOutputPath.fileSystemRepresentation);
        if (resolvedHardlink != nil) {
            // Point the hardlink at the already-extracted copy inside the
            // extraction directory instead of a cwd-relative archive name.
            archive_entry_set_hardlink(entry, resolvedHardlink.fileSystemRepresentation);
        }

        r = archive_write_header(ext, entry);
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(ext));
        if (r < ARCHIVE_WARN) {
            result = 1;
            break;
        } else if (archive_entry_size(entry) > 0) {
            r = copy_data(a, ext, progress);
            if (r < ARCHIVE_OK)
                fprintf(stderr, "%s\n", archive_error_string(ext));
            if (r < ARCHIVE_WARN) {
                result = 1;
                break;
            }
        }
        r = archive_write_finish_entry(ext);
        if (r < ARCHIVE_OK)
            fprintf(stderr, "%s\n", archive_error_string(ext));
        if (r < ARCHIVE_WARN) {
            result = 1;
            break;
        }
    }
    archive_read_close(a);
    archive_read_free(a);
    archive_write_close(ext);
    archive_write_free(ext);

    return result;
}
