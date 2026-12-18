# Layout regression checks

Run `./Tests/run.sh` from the project root on macOS. It builds the production layout code with Swift and AppKit and uses synthetic applications. The script also exercises the app store against an in-memory SwiftData container. With the standalone command line tools, it uses Python 3 to expand the two model declarations into native SwiftData conformances because the `SwiftDataMacros` plugin is only in Xcode.

The store tests also exercise a disposable read-only SQLite database. The three expected SwiftData write failures demonstrate rollback and retry behavior. Storage tests check WAL recovery, snapshot integrity, independent preferences and refusal to replace existing data.

The localization tests use disposable bundles to check Chinese app names, regional language selection, localized error messages, name search and every literal interface key.

## Apple silicon preview

Run `./Tests/build-preview.sh` from the project root to create the preview app and DMG in `dist`, or pass a new directory as the first argument. This build is for the Swift 6.1 command line tools and macOS 15.5 SDK. It uses the system SwiftData runtime, AppKit glass views where available and the repository's PNG icon. The full Xcode target continues to use its own SDK, macros and assets.

Quit the previous preview before opening `启动台预览版.app`. The previews share a temporary layout and a bundle ID separate from the installed app. For manual QA, launch the preview with the optional `--verify-drag` argument to direct changes to a second temporary store. Both modes leave the installed app's store alone. The package is locally signed for testing and has no Apple notarization.

## Motion and placement

Under the ellipsis menu, change drag animation speed (0.5× to 2×) and the delay before icons move aside (0.2 to 2 seconds). The defaults are 1× and 1 second. Pointer tracking is independent of both settings.

1. Drop A between B and C from either side, before and after the delay. Confirm the resulting sequence B, A, C. Drag across rows to check that the row ends wrap without cutting through the other icons.
2. At half speed, drag over another app. Its thumbnail should shrink into the top-right position. Release and check that the incoming icon settles in the top-left position. Try adding a third, fourth and fifth member. The fifth should disappear into the folder without replacing any of the four visible members.
3. Open a folder and rearrange the apps. Close it, change the speed and repeat. Relaunch to confirm both slider values persist.

## Folder drops

The automated tests replay 18 slow approaches across six directions and three icon sizes. Each trace covers eight seconds of pointer movement in simulated time. The in-memory store test checks saved folder membership, order and neighboring slots after a reload.

1. Drag one app slowly onto another. Release as soon as the outline appears, then repeat with an existing folder. The target stays in place as you approach the center.
2. Hold still at the outer edge of an occupied cell for a second to preview reordering. Move into its center and check that the original icon becomes a folder target again. Release on the edge to reorder instead.
3. Move into a different cell, flip a page or press Option before the second elapses. The previous cell must never shift after the pointer has left it. Small movements around a highlighted icon should keep the same target.

## Manual drag check

Use `./Tests/run-isolated.sh` with Xcode 26 and a macOS 26 SDK or newer. The script builds a Debug app under a temporary directory, checks the bundle identifier and launches that executable directly. It uses separate preferences under `Kevin.LaunchNow.DragTest` and a test store in the temporary directory under `LaunchNow-DragTest/Data.store`. Relaunch the same test build to check persistence. The normal scheme uses the persistent LaunchNow Local directory.

1. In windowed and fullscreen mode, move an icon from page 1 to an empty slot on page 2. Move it back into a full page. Check that a single icon remains and the spill stops at the first page with space.
2. Keep dragging through several page edges. Release immediately after a flip, then repeat while holding Option over empty space. Check that the active page receives the drop and the Option attempt leaves the layout unchanged.
3. Drag a folder from page 2 to page 1. Check the folder name and member order. Drag one member out of the folder to another page, then onto a different folder. Check the source and destination.
4. Refresh, quit the test app and relaunch. Check page order, folder contents, hidden apps and search results. Compare by app path because separate installations can share a name.
