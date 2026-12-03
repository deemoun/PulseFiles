# PulseFiles

PulseFiles is a keyboard-first file manager for macOS. Open a source folder on the left and a destination on the right to copy files, compare two directories, or browse a ZIP while keeping your place. Each pane has its own tabs and navigation history.

<p align="center">
  <img src="PulseFiles/Resources/PulseFilesAppIconSource.png" alt="PulseFiles app icon" width="128">
</p>

![PulseFiles showing the Pictures and home folders side by side, with the Inspector displaying details for the selected folder.](docs/images/pulsefiles-dual-pane.png)

## Install

PulseFiles requires **macOS 13 Ventura or later**. The universal app runs on Intel and Apple Silicon Macs.

For a packaged build, check [GitHub Releases](https://github.com/deemoun/PulseFiles/releases). Choose the **macOS universal ZIP** from the release assets, unzip it, and drag **PulseFiles.app** to **Applications**. You can find the installed version and build number under **PulseFiles → About PulseFiles**.

You can also download an unsigned build from [GitHub Actions](https://github.com/deemoun/PulseFiles/actions/workflows/unsigned-universal.yml). Sign in to GitHub, open a successful build on `main`, and download the universal artifact. Unzip the artifact, then unzip the PulseFiles ZIP inside. macOS may ask for confirmation before opening an unsigned app.

## Copy your first file

1. Open the destination folder in the right pane. Use **⌘⇧G** to enter a folder path directly.
2. Press **Tab** to switch to the left pane. Open the source folder and select the files you want.
3. Press **F5** to copy them to the right pane. If a filename already exists, review the conflict and choose whether to replace it, skip it, or cancel.

**F6** moves the selection. On a MacBook, **⇧⌘K** opens the Keyboard Command Guide, where **5** copies and **6** moves without using the function row. **⌘.** cancels an active operation. Items already transferred can remain in the destination.

## Compare two folders

Open one folder in each pane and choose **Command → Compare Panes** (**⌥⇧⌘C**). PulseFiles compares the current folder level and shows which names appear on one side and which pairs differ in type, size, or modification time. Both panes need a complete listing. Quick Search filters are ignored, and hidden entries are included when both panes show them.

To check whether two files contain exactly the same bytes, select their row and choose **Verify File Contents**. Comparison is read-only and preserves the selections in both panes.

## Browse and preview

- **ZIP archives.** Press **Return** on a ZIP to browse its folders, filenames, and uncompressed sizes. The browser reads stored and Deflate entries without extracting them. Press **Escape** to return to your pane.
- **File previews.** Press **Space** for Quick Look or **F3** for the built-in read-only text and hex viewer. The viewer shows a bounded preview of large files.
- **Directory tree.** Press **⌥⌘T**, use the arrow keys to expand or collapse folders, and press **Return** to open the selected folder in the active pane.
- **Folder search.** Choose **Go → Search This Folder…** to search subfolders. For a name in the current listing, use the pane’s Quick Search.

## Everyday shortcuts

| Shortcut | Action |
| --- | --- |
| Tab | Switch panes |
| Return / ⌘↑ | Open the selected item / go to the parent folder |
| ⌘[ / ⌘] | Go back / forward in the active pane |
| ⌘T / ⌘W | Open / close a tab in the active pane |
| F2 | Rename the focused item |
| F5 / F6 | Copy / move the selection to the opposite pane |
| F7 / ⇧F7 | Create a folder / file |
| F8 | Trash the selection using your configured deletion settings |
| ⌘⇧. | Show or hide hidden files |
| ⇧⌘K | Open the Keyboard Command Guide |

## File access and terminal

If macOS asks for folder access, choose the folder you intend to use. For cloud files, network shares, and removable drives, check that the files are available before moving them. If you rely on Finder tags, permissions, or other provider-specific metadata, verify the destination copy before removing the original.

The optional terminal is disabled by default. Enable it in **Settings** to open a shell in the active pane’s authorized folder. Shell commands run with your account’s permissions and can change or delete files directly.

## Build from source

On a Mac with Swift 5.9 or later and Xcode or compatible Command Line Tools installed, run:

```sh
git clone https://github.com/deemoun/PulseFiles.git
cd PulseFiles
./scripts/build_release_app.sh --local-unsigned
open artifacts/development/unsigned-release/PulseFiles.app
```

For development, `./scripts/build_app.sh --run` builds and launches the debug app. See the [contributor guide](CONTRIBUTING.md), [architecture and testing guide](DOCUMENTATION.md), and [release checklist](RELEASE_CHECKLIST.md).

## Support and license

Report bugs or request features through [GitHub Issues](https://github.com/deemoun/PulseFiles/issues). Include your macOS version and the version shown in **About PulseFiles**. For private security reports or questions about data handling, see the [security policy](SECURITY.md) and [privacy policy](PRIVACY.md).

PulseFiles is free software under **GPL-3.0-or-later**, provided without warranty. To get the corresponding source for a published binary, download the source archive for its release tag, including the build and packaging scripts. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
