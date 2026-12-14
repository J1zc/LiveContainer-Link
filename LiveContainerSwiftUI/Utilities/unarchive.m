#import "unarchive.h"

#include "archive.h"
#include "archive_entry.h"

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

    NSString* standardizedExtractionPath = extractionPath.stringByStandardizingPath;
    NSString* extractionPrefix = [standardizedExtractionPath isEqualToString:@"/"]
        ? @"/" : [standardizedExtractionPath stringByAppendingString:@"/"];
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
        NSString* fullOutputPath = [[extractionPath stringByAppendingPathComponent:currentFile] stringByStandardizingPath];

        // Path traversal guard: every entry must land inside the
        // extraction directory. Entries that escape it (../, absolute
        // paths that resolve outside, ...) are skipped, as are link
        // entries whose target resolves outside and special files
        // (devices, fifos, sockets) that have no place in an IPA.
        // Skipping is safe here: archive_read_next_header discards the
        // skipped entry's data on the next iteration.
        BOOL insideExtractionPath = [fullOutputPath isEqualToString:standardizedExtractionPath]
            || [fullOutputPath hasPrefix:extractionPrefix];
        if (!insideExtractionPath) {
            fprintf(stderr, "skipping entry outside extraction path: %s\n", entryPathname);
            continue;
        }
        __LA_MODE_T fileType = archive_entry_filetype(entry);
        if (fileType != AE_IFREG && fileType != AE_IFDIR && fileType != AE_IFLNK) {
            fprintf(stderr, "skipping special file entry: %s\n", entryPathname);
            continue;
        }
        const char* symlinkTarget = archive_entry_symlink(entry);
        const char* hardlinkTarget = archive_entry_hardlink(entry);
        if (symlinkTarget != NULL || hardlinkTarget != NULL) {
            NSString* target = [NSString stringWithUTF8String:(symlinkTarget != NULL ? symlinkTarget : hardlinkTarget)];
            NSString* resolvedTarget;
            if (target.isAbsolutePath) {
                resolvedTarget = target.stringByStandardizingPath;
            } else if (symlinkTarget != NULL) {
                // Symlink targets are relative to the link's directory.
                resolvedTarget = [[fullOutputPath.stringByDeletingLastPathComponent
                    stringByAppendingPathComponent:target] stringByStandardizingPath];
            } else {
                // Hardlink targets name another entry in the archive,
                // i.e. they are relative to the extraction root.
                resolvedTarget = [[extractionPath stringByAppendingPathComponent:target] stringByStandardizingPath];
            }
            if (![resolvedTarget isEqualToString:standardizedExtractionPath]
                && ![resolvedTarget hasPrefix:extractionPrefix]) {
                fprintf(stderr, "skipping link entry pointing outside extraction path: %s\n", entryPathname);
                continue;
            }
        }

        //printf("extracting %@ to %@\n", currentFile, fullOutputPath);
        archive_entry_set_pathname(entry, fullOutputPath.fileSystemRepresentation);
        if (hardlinkTarget != NULL) {
            // Point the hardlink at the already-extracted copy inside the
            // extraction directory instead of a cwd-relative archive name.
            NSString* resolvedHardlink = [[extractionPath stringByAppendingPathComponent:
                [NSString stringWithUTF8String:hardlinkTarget]] stringByStandardizingPath];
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
