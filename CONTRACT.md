# Ntonia Files v1 architecture contract

Native UIKit app, Swift 5, iOS deployment target 15.0, iPhone + iPad. Simplified Chinese primary UI, light/dark automatic. App display name `Ntonia 文件`; bundle id `com.ntonia.files`. This is ordinary sandboxed file manager, NOT unrestricted root browser. Sources in App/, no SwiftUI.

## Backend (Storage.swift, ArchiveService.swift)
Use Foundation + UniformTypeIdentifiers and ZIPFoundation 0.9.19. Main UI operations dispatch background for blocking IO. Define these types and signatures EXACTLY (can add methods):

```
struct FileItem {
 let url: URL
 let name: String
 let isDirectory: Bool
 let size: Int64
 let modified: Date
 var isHidden: Bool { ... }
 var isArchive: Bool { ... } // zip only
}
struct TrashEntry: Codable {
 let id: String
 let originalPath: String
 let originalName: String
 let trashedAt: Date
 let storedName: String
 var url: URL { ... }
}
struct FolderBookmark: Codable {
 let id: String
 var name: String
 var data: Data
}
enum ClipboardMode { case copy, move }
final class FileStore {
 static let shared: FileStore
 let documentsURL: URL
 let trashURL: URL // Application Support/Trash, OUTSIDE Documents
 var clipboardURLs: [URL] { get }
 var clipboardMode: ClipboardMode { get }
 var hasClipboard: Bool { get }
 func list(_ folder: URL, showHidden: Bool = false) throws -> [FileItem]
 func uniqueURL(in folder: URL, name: String) -> URL
 func createFolder(in folder: URL, name: String) throws
 func createText(in folder: URL, name: String) throws -> URL
 func rename(_ url: URL, to name: String) throws
 func setClipboard(_ urls: [URL], mode: ClipboardMode, scope: URL?)
 func paste(into folder: URL) throws -> [URL]
 func importFiles(_ urls: [URL], into folder: URL) throws -> [URL]
 func moveToTrash(_ urls: [URL]) throws
 func trashEntries() throws -> [TrashEntry]
 func restore(_ entry: TrashEntry) throws -> URL
 func deleteForever(_ entries: [TrashEntry]) throws
 func emptyTrash() throws
 func bookmarks() -> [FolderBookmark]
 func addBookmark(_ url: URL) throws
 func removeBookmark(id: String)
 func resolveBookmark(_ bookmark: FolderBookmark) throws -> URL
}
final class ArchiveService {
 static let shared: ArchiveService
 func compress(_ urls: [URL], into folder: URL, name: String) throws -> URL
 func extract(_ archive: URL, into folder: URL) throws -> URL
}
```
Do not follow symlinks in archives, reject unsafe entry names/ZIP-slip/symlinks, cap entry count and uncompressed bytes, destination folder isolated; partial extract cleaned up. Restore resolves external security-scoped bookmark if possible; if original location unavailable, restore to documents. Preserve non-destructively on collisions. For partial batch failures throw detailed counts. Locks or serial queue for shared clipboard and trash/bookmark metadata; no main-thread blocking for expensive files.

## Browser UI (BrowserViewController.swift, LocationsViewController.swift, TrashViewController.swift)
```
final class BrowserViewController: UIViewController {
 init(folder: URL, scope: URL? = nil) // scope is original bookmarked root; manage active scope as needed
}
final class LocationsViewController: UITableViewController {}
final class TrashViewController: UITableViewController {}
```
Three root tabs: Files(browser documents), Locations, Trash. Browser supports search current folder, sort name/date/size, folders-first, show hidden toggle, multi-selection and toolbars, context menu rename/copy/cut/share/ZIP/unzip/trash/info, toolbar paste, new folder/text, import picker as copy; locations supports UIDocumentPicker folder asCopy=false and saved bookmarks. Use scoped folder access throughout clipboard ops. Show errors, never pretend success. Batch move/empty/permanent delete must confirm in native UIAlertController. Browser trash action should also confirm; archive operations show blocking spinner while async. Implement pleasant list with system colors/symbols, compact storage cards if easy, empty states. Avoid unavailable API before iOS15. No photos permission needed.

## Preview UI (PreviewCoordinator.swift, TextEditorViewController.swift, ImagePreviewViewController.swift)
```
@MainActor enum PreviewCoordinator {
 static func open(_ url: URL, from presenter: UIViewController)
}
```
Use AVPlayerViewController for supported local video/audio, image viewer zoom/pan and share for safe-sized images, text editor with read/write save and encoding detection plus unsaved changes confirmation. QuickLook fallback for PDF/Office/unknown. Keep QL data source alive with controller owner, not singleton dangling ref. No security scope stop by preview (browser owns active scope). Max editable text ~4MiB; no eager reading huge image/whole binary. Prefer image downsampling. Use Chinese UI and dark/light colors.

## App integration (main agent owns)
AppDelegate.swift, SceneDelegate.swift, AppCoordinator.swift, Info.plist, Assets.xcassets icons, project.yml, .github/workflows/build.yml, Scripts, README, LICENSE. SceneDelegate handles file import via openURL in background copy to documents; AppCoordinator creates tabs.

No networking or analytics inside app. No runtime secrets; no credential files in repo. Agents each write only their specified files. Main agent integrates compile and fixes.
