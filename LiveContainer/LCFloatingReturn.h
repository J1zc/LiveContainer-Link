//
//  LCFloatingReturn.h
//  Built-in floating return button, implemented in LiveContainer's own
//  source (LiveContainerShared). No TweakLoader injection is involved:
//  invokeAppMain calls LCFloatingReturnInstall() right before jumping to
//  the guest's main, in both classic mode (host process becomes the
//  guest) and multitask mode (LiveProcess extension process).
//

#import <Foundation/Foundation.h>

/// Registers the overlay observers for the guest that is about to launch.
/// Idempotent; a no-op for the built-in SideStore. The button appears once
/// the guest's scene activates, regardless of the guest's TweakLoader
/// settings (dontInjectTweakLoader / dontLoadTweakLoader).
void LCFloatingReturnInstall(void);
