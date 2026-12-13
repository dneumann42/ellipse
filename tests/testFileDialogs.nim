import std/[options, unittest]
import ellipse/fileDialogs

suite "file filters":
  test "extensions join with semicolons and lose their dots":
    check fileFilter("World", ["nif"]) == FileFilter(name: "World", pattern: "nif")
    check fileFilter("World", [".nif", "world"]).pattern == "nif;world"
    check fileFilter("All", ["*"]).pattern == "*"

  test "invalid filters raise SDLError":
    expect SDLError:
      discard fileFilter("", ["nif"])
    expect SDLError:
      discard fileFilter("World", [])
    expect SDLError:
      discard fileFilter("World", [""])
    expect SDLError:
      discard fileFilter("World", ["nif;exe"])
    expect SDLError:
      discard fileFilter("World", ["*", "nif"])

suite "file dialogs without a window":
  test "launching against no window raises SDLError":
    expect SDLError:
      discard openFileDialog(nil)
    expect SDLError:
      discard saveFileDialog(nil)
    expect SDLError:
      discard openFolderDialog(nil)

  test "no results are queued and nothing is pending":
    check takeFileDialogResult().isNone
    check pendingFileDialogs() == 0