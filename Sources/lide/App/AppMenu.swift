import AppKit

extension AppDelegate {
    func buildMenu() -> NSMenu {
        let main = NSMenu()
        func item(_ t: String, _ a: Selector, _ k: String, _ m: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = m
            i.tag = tag
            return i
        }
        func sub(_ title: String, _ items: [NSMenuItem]) {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let holder = NSMenuItem()
            holder.submenu = m
            main.addItem(holder)
        }
        let find = #selector(NSResponder.performTextFinderAction(_:))
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recent.submenu = NSMenu(title: "Open Recent")
        recent.submenu?.delegate = self
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!), down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!), right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        sub("lide", [
            item("Settings…", #selector(showSettings(_:)), ","),
            .separator(),
            item("Hide lide", #selector(NSApplication.hide(_:)), "h"),
            .separator(),
            item("Quit lide", #selector(NSApplication.terminate(_:)), "q"),
        ])
        sub("File", [
            item("New File", #selector(newFile(_:)), "n"),
            item("Open File…", #selector(openFile(_:)), "o"),
            item("Open Folder…", #selector(openFolder(_:)), "o", [.command, .option]),
            item("Add Folder to Workspace…", #selector(addFolderToWorkspace(_:)), ""),
            recent,
            item("Open Recent Folder…", #selector(openRecentPalette(_:)), "r", .control),
            .separator(),
            item("Go to File…", #selector(goToFile(_:)), "p"),
            item("Go to Line…", #selector(goToLine(_:)), "g", .control),
            item("Command Palette…", #selector(commandPalette(_:)), "p", [.command, .shift]),
            item("Find in Files…", #selector(findInFiles(_:)), "f", [.command, .shift]),
            item("Replace in Files…", #selector(replaceInFiles(_:)), "h", [.command, .shift]),
            .separator(),
            item("Save", #selector(save(_:)), "s"),
            item("Close Tab", #selector(closeTab(_:)), "w"),
        ])
        sub("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Find…", find, "f", tag: 1),
            item("Find and Replace…", find, "f", [.command, .option], tag: 12),
            item("Find Next", find, "g", tag: 2),
            item("Find Previous", find, "g", [.command, .shift], tag: 3),
            .separator(),
            item("Toggle Comment", #selector(EditorTextView.toggleComment(_:)), "/"),
            item("Move Line Up", #selector(EditorTextView.moveLineUp(_:)), up, .option),
            item("Move Line Down", #selector(EditorTextView.moveLineDown(_:)), down, .option),
            item("Duplicate Line Up", #selector(EditorTextView.duplicateLineUp(_:)), up, [.option, .shift]),
            item("Duplicate Line Down", #selector(EditorTextView.duplicateLineDown(_:)), down, [.option, .shift]),
            item("Format Document", #selector(formatDocument(_:)), "f", [.option, .shift]),
            item("Quick Fix…", #selector(quickFix(_:)), "."),
            item("Revert Change", #selector(revertChange(_:)), "z", [.command, .option]),
            item("Show Changes", #selector(showChanges(_:)), ""),
            .separator(),
            item("Add Next Occurrence", #selector(EditorTextView.addNextOccurrence(_:)), "d"),
            item("Select All Occurrences", #selector(EditorTextView.selectAllOccurrences(_:)), "l", [.command, .shift]),
            item("Expand Selection", #selector(EditorTextView.expandSelection(_:)), right, [.control, .shift, .command]),
            item("Shrink Selection", #selector(EditorTextView.shrinkSelection(_:)), left, [.control, .shift, .command]),
        ])
        func fkey(_ k: Int) -> String { String(UnicodeScalar(k)!) }
        let hints = item("Inlay Hints", #selector(toggleInlayHints(_:)), "")
        hints.state = Prefs.inlayHints ? .on : .off
        let blame = item("Inline Git Blame", #selector(toggleBlame(_:)), "")
        blame.state = Prefs.inlineBlame ? .on : .off
        let icons = NSMenuItem(title: "File Icons", action: nil, keyEquivalent: "")
        icons.submenu = NSMenu(title: "File Icons")
        for t in IconTheme.allCases {
            let i = NSMenuItem(title: t.rawValue, action: #selector(setIconTheme(_:)), keyEquivalent: "")
            i.representedObject = t.rawValue
            icons.submenu?.addItem(i)
        }
        sub("View", [
            icons,
            .separator(),
            item("Font…", #selector(showFonts(_:)), ""), // Cmd-T is project symbols, as in VS Code
            item("Bigger", #selector(biggerFont(_:)), "="),
            item("Smaller", #selector(smallerFont(_:)), "-"),
            item("Default Size", #selector(resetFont(_:)), "0"),
            .separator(),
            hints,
            blame,
            .separator(),
            item("Split Editor", #selector(toggleSplit(_:)), "\\"),
            .separator(),
            item("Fold", #selector(fold(_:)), "[", [.command, .option]),
            item("Unfold", #selector(unfold(_:)), "]", [.command, .option]),
            item("Fold All", #selector(foldAll(_:)), ""),
            item("Unfold All", #selector(unfoldAll(_:)), ""),
            .separator(),
            item("Next Tab", #selector(nextTab(_:)), "}"),
            item("Previous Tab", #selector(prevTab(_:)), "{"),
        ])
        sub("Go", [
            item("Back", #selector(goBack(_:)), "-", .control),
            item("Forward", #selector(goForward(_:)), "_", [.control, .shift]),
            .separator(),
            item("Go to Symbol in File…", #selector(goToSymbol(_:)), "o", [.command, .shift]),
            item("Go to Symbol in Project…", #selector(goToProjectSymbol(_:)), "t"),
            item("Find References", #selector(findReferences(_:)), fkey(NSF12FunctionKey), .shift),
            item("Rename Symbol…", #selector(renameSymbol(_:)), fkey(NSF2FunctionKey), []),
            .separator(),
            item("Problems", #selector(showProblems(_:)), "m", [.command, .shift]),
            item("Next Problem", #selector(nextProblem(_:)), fkey(NSF8FunctionKey), []),
            item("Previous Problem", #selector(previousProblem(_:)), fkey(NSF8FunctionKey), .shift),
        ])
        return main
    }
}
