// BeadsRunnerTests.swift
// The bd update commands that saving the edit form runs (BeadsRunner.swift).

import Foundation

@MainActor func beadsRunnerTests() {
    var original = IssueFormFields()
    original.title = "Title"
    original.labels = "ui, docs"
    original.notes = "Old notes"
    original.assignee = "someone"

    test("BeadsRunner: saving sends only what changed") {
        var fields = original
        check(BeadsRunner.updateFlags(fields: fields, original: original), [])
        fields.title = "New title"
        fields.assignee = ""
        check(BeadsRunner.updateFlags(fields: fields, original: original), [["--title", "New title", "--assignee", ""]])
    }

    test("BeadsRunner: labels can be replaced and cleared") {
        var fields = original
        fields.labels = "ui, claude"
        check(BeadsRunner.updateFlags(fields: fields, original: original), [["--set-labels", "ui", "--set-labels", "claude"]])
        fields.labels = ""
        check(BeadsRunner.updateFlags(fields: fields, original: original), [["--set-labels", ""]])
    }

    test("BeadsRunner: replaced notes are forced, in a command of their own") {
        var fields = original
        fields.title = "New title"
        fields.notes = "New notes"
        check(BeadsRunner.updateFlags(fields: fields, original: original),
              [["--title", "New title"], ["--notes", "New notes", "--force"]])
        fields = original
        fields.notes = ""
        check(BeadsRunner.updateFlags(fields: fields, original: original), [["--clear-notes"]])
        check(BeadsRunner.updateFlags(fields: original, original: fields), [["--notes", "Old notes"]])
    }

    test("BeadsRunner: notes changed elsewhere since the form opened are not overwritten") {
        // Answers `bd show` with the current notes and records any update.
        let log = TestIsolation.directory.appendingPathComponent("updates")
        let bd = TestIsolation.bin.appendingPathComponent("bd")
        try #"""
        #!/bin/sh
        case "$1" in
        show) echo '[{"id": "x-1", "title": "Title", "status": "open", "priority": 2, "updated_at": "2026-11-02T00:00:00Z", "notes": "Old notes, and a reply"}]' ;;
        *) echo "$*" >> "\(LOG)" ;;
        esac
        """#.replacingOccurrences(of: "\\(LOG)", with: log.path).write(to: bd, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bd.path)
        defer { try? FileManager.default.removeItem(at: bd) }

        var fields = original
        fields.title = "New title"
        fields.notes = "My notes"
        var refused = false
        do { try BeadsRunner.update(id: "x-1", fields: fields, original: original, workingDirectory: "") } catch {
            refused = error.localizedDescription.contains("notes have changed")
        }
        check(refused, true)
        check(FileManager.default.fileExists(atPath: log.path), false)

        // The notes match what is being saved, as after a Save that failed part way.
        fields.notes = "Old notes, and a reply"
        try BeadsRunner.update(id: "x-1", fields: fields, original: original, workingDirectory: "")
        check(try String(contentsOf: log, encoding: .utf8), "update x-1 --title New title\n")
    }
}
