import CryptoKit
import Foundation
import SmithCore

/// Deterministic pure-Swift workflow plist generator for `Cobblesmith Notes Bridge` (`workflowVersion: 1`).
///
/// The workflow reads one JSON request file, singles out the target **Note** by exact title plus one body line,
/// runs the matching public Notes action, and outputs a status marker.
public enum NotesShortcutsWorkflowGenerator {
    typealias Node = [String: Any]

    static let okStatus = "COBBLE_NOTES_BRIDGE_V1_OK"
    static let refusedMarker = "_REFUSED"
    /// Every request carries all of these as strings, so the workflow never prompts for a missing value.
    static let requestKeys = ["action", "title", "scopeText", "text", "section", "prepend", "change", "tag"]

    private static let refusedStatus = "COBBLE_NOTES_BRIDGE_V1_REFUSED"
    private static let defaultFolder = "applenotes:folder/DefaultFolder-CloudKit"
    private static var notesIntent: Node {
        ["BundleIdentifier": "com.apple.Notes", "TeamIdentifier": "0000000000", "Name": "Notes"]
    }

    public static func generateUnsignedPlistData() throws -> Data {
        let actions = requestActions() + createMarkdownBranch() + selectTarget()
            + appendBranch("md", action: "append-markdown", markdown: true)
            + appendBranch("txt", action: "append-text", markdown: false)
            + appendHTMLBranch() + pinBranch() + attachAndChecklistBranches() + tagBranches() + pdfBranch()
            + ["exact-body", "exact-name", "one"].map { end("target-" + $0) }
            + done("refused", status: refusedStatus)
        let workflow: Node = [
            "WFWorkflowName": NotesShortcutsManifest.shortcutName,
            "WFWorkflowActions": actions,
            "WFWorkflowClientVersion": "2600",
            "WFWorkflowMinimumClientVersion": 900,
            "WFWorkflowMinimumClientVersionString": "900",
            "WFWorkflowTypes": [String](),
            "WFWorkflowHasShortcutInputVariables": true,
            "WFWorkflowHasOutputAction": true,
            "WFWorkflowInputContentItemClasses": [
                "WFStringContentItem", "WFDictionaryContentItem", "WFGenericFileContentItem"
            ],
            "WFWorkflowOutputContentItemClasses": ["WFStringContentItem", "WFPDFContentItem"],
            "WFWorkflowIcon": ["WFWorkflowIconStartColor": 4_251_333_119, "WFWorkflowIconGlyphNumber": 59_507],
            "WFWorkflowImportQuestions": [String]()
        ]
        do {
            return try PropertyListSerialization.data(fromPropertyList: workflow, format: .xml, options: 0)
        } catch {
            throw SmithError(
                code: "notes_shortcut_generation_failed",
                message: "The helper Shortcut workflow could not be generated.",
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }

    // MARK: - Branches

    /// Reads the request file (first input) and the optional attachment (last input), then every request key.
    private static func requestActions() -> [Node] {
        let input = token(["Type": "ExtensionInput"])
        var actions = [
            action("is.workflow.actions.comment", "about", [
                "WFCommentActionText": "Cobblesmith Notes Bridge v1. Background-only Apple Notes helper that "
                    + "Cobblesmith.app runs by UUID inside its serialized Notes Write Lane and verifies afterwards."
            ]),
            action("is.workflow.actions.getitemfromlist", "request-file",
                   ["WFInput": input, "WFItemSpecifier": "First Item"]),
            action("is.workflow.actions.getitemfromlist", "attachment",
                   ["WFInput": input, "WFItemSpecifier": "Last Item"]),
            action("is.workflow.actions.detect.dictionary", "request", ["WFInput": output("request-file")])
        ]
        for key in requestKeys {
            actions.append(action("is.workflow.actions.getvalueforkey", key + "-val", [
                "WFInput": output("request"), "WFDictionaryKey": key, "WFGetDictionaryValueType": "Value"
            ]))
            actions.append(text(key, textToken(output(key + "-val"))))
        }
        return actions
    }

    /// Creates in the default iCloud folder; the caller moves the new Note when another folder was asked for.
    private static func createMarkdownBranch() -> [Node] {
        var descriptor = notesIntent
        descriptor["AppIntentIdentifier"] = "CreateNoteLinkAction"
        let create = action("com.apple.mobilenotes.SharingExtension", "created-md", [
            "WFCreateNoteInput": textToken(output("text")),
            "interpretAsMarkdown": true,
            "OpenWhenRun": false,
            "WFNoteGroup": ["DisplayString": "Notes", "Identifier": defaultFolder],
            "folder": [
                "identifier": defaultFolder, "subtitle": ["key": "Notes"], "symbol": ["systemName": "folder"],
                "title": ["key": "Notes"]
            ] as Node,
            "AppIntentDescriptor": descriptor
        ])
        return [condition("op-create-md", output("action"), "create-markdown"), create]
            + done("op-create-md") + [end("op-create-md")]
    }

    /// Leaves three open conditionals: exactly one Note matches, its name is the title, its body holds the line.
    private static func selectTarget() -> [Node] {
        let templates: [Node] = [("Name", "title"), ("Body", "scopeText")].map { property, key in
            ["Property": property, "Operator": 99, "Removable": true,
             "Values": ["String": textToken(output(key))]]
        }
        let filter = action("is.workflow.actions.filter.notes", "target", [
            "WFContentItemLimitEnabled": false,
            "WFContentItemFilter": [
                "WFSerializationType": "WFContentPredicateTableTemplate",
                "Value": [
                    "WFActionParameterFilterPrefix": 1,
                    "WFContentPredicateBoundedDate": false,
                    "WFActionParameterFilterTemplates": templates
                ] as Node
            ] as Node
        ])
        return [
            filter,
            action("is.workflow.actions.count", "target-count", ["Input": output("target"), "WFCountType": "Items"]),
            text("target-count-text", textToken(output("target-count"))),
            condition("target-one", output("target-count-text"), "1"),
            property("target-name", of: "target", "Name"),
            condition("target-exact-name", output("target-name"), textToken(output("title"))),
            property("target-body", of: "target", "Body"),
            condition("target-exact-body", output("target-body"), textToken(output("scopeText")), mode: 99)
        ]
    }

    /// Branches on a non-empty `section` and on `prepend == "true"`.
    private static func appendBranch(_ prefix: String, action name: String, markdown: Bool) -> [Node] {
        func pair(_ label: String, section: Bool) -> [Node] {
            [
                condition(label, output("prepend"), "true"),
                append(label + "-first", source: textToken(output("text")), markdown: markdown, prepend: true,
                       section: section),
                otherwise(label),
                append(label + "-last", source: textToken(output("text")), markdown: markdown, prepend: false,
                       section: section),
                end(label)
            ]
        }
        let hasSection = prefix + "-has-section"
        let opening = [
            condition("op-append-" + prefix, output("action"), name),
            condition(hasSection, output("section"), "", mode: 5)
        ]
        return opening + pair(prefix + "-section", section: true) + [otherwise(hasSection)]
            + pair(prefix + "-plain", section: false) + [end(hasSection)]
            + done("op-append-" + prefix) + [end("op-append-" + prefix)]
    }

    /// Native tables and Note Links arrive as HTML; the rich text must stay inside a text token to survive.
    private static func appendHTMLBranch() -> [Node] {
        [
            condition("op-append-html", output("action"), "append-html"),
            action("is.workflow.actions.getrichtextfromhtml", "html-rich", ["WFHTML": output("text")]),
            append("html-appended", source: textToken(output("html-rich")), markdown: false, prepend: false,
                   section: false)
        ] + done("op-append-html") + [end("op-append-html")]
    }

    private static func pinBranch() -> [Node] {
        func change(_ label: String, _ operation: String) -> [Node] {
            [
                condition(label, output("change"), operation),
                native("PinNotesLinkAction", label + "-done", ["entities": output("target"), "operation": operation]),
                end(label)
            ]
        }
        return [condition("op-pin", output("action"), "set-pinned")] + change("pin-add", "add")
            + change("pin-remove", "remove") + done("op-pin") + [end("op-pin")]
    }

    private static func attachAndChecklistBranches() -> [Node] {
        let attach = native("AddFileAttachmentLinkAction", "file-added", [
            "file": output("attachment"), "note": output("target")
        ])
        let checklist = native("CreateChecklistItemLinkAction", "checklist-created", [
            "noteEntity": output("target"), "name": textToken(output("text")), "OpenWhenRun": false
        ])
        return [condition("op-add-file", output("action"), "add-file"), attach]
            + done("op-add-file") + [end("op-add-file")]
            + [condition("op-checklist-add", output("action"), "create-checklist-item"), checklist]
            + done("op-checklist-add") + [end("op-checklist-add")]
    }

    private static func tagBranches() -> [Node] {
        func branch(_ label: String, _ name: String, _ intent: String) -> [Node] {
            [
                condition(label, output("action"), name),
                native("CreateTagLinkAction", label + "-tag", ["name": textToken(output("tag")), "OpenWhenRun": false]),
                native(intent, label + "-applied", ["notes": output("target"), "tags": output(label + "-tag")])
            ] + done(label) + [end(label)]
        }
        return branch("op-tag-add", "add-tag", "AddTagsToNotesLinkAction")
            + branch("op-tag-remove", "remove-tag", "RemoveTagsFromNotesLinkAction")
    }

    /// The PDF itself is the output, so the caller asks `shortcuts run` for `com.adobe.pdf`.
    private static func pdfBranch() -> [Node] {
        [
            condition("op-pdf", output("action"), "export-pdf"),
            action("is.workflow.actions.makepdf", "note-pdf", ["WFInput": output("target")]),
            action("is.workflow.actions.output", "op-pdf-out", ["WFOutput": output("note-pdf")]),
            end("op-pdf")
        ]
    }

}

// MARK: - Nodes

extension NotesShortcutsWorkflowGenerator {
    private static func append(_ label: String, source: Node, markdown: Bool, prepend: Bool, section: Bool) -> Node {
        var descriptor = notesIntent
        descriptor["AppIntentIdentifier"] = "AppendToNoteLinkAction"
        var parameters: Node = ["WFInput": source, "WFNote": output("target"), "AppIntentDescriptor": descriptor]
        if markdown { parameters["interpretAsMarkdown"] = true }
        if prepend { parameters["operation"] = "prepend" }
        if section { parameters["section"] = textToken(output("section")) }
        return action("is.workflow.actions.appendnote", label, parameters)
    }

    private static func native(_ intent: String, _ label: String, _ parameters: Node) -> Node {
        var descriptor = notesIntent
        descriptor["AppIntentIdentifier"] = intent
        var all = parameters
        all["AppIntentDescriptor"] = descriptor
        all["ShowWhenRun"] = false
        return action("com.apple.Notes." + intent, label, all)
    }

    private static func done(_ label: String, status: String = okStatus) -> [Node] {
        [
            text(label + "-ok", status),
            action("is.workflow.actions.output", label + "-out", ["WFOutput": textToken(output(label + "-ok"))])
        ]
    }

    private static func text(_ label: String, _ value: Any) -> Node {
        action("is.workflow.actions.gettext", label, ["WFTextActionText": value])
    }

    private static func property(_ label: String, of source: String, _ name: String) -> Node {
        var value = reference(source)
        value["Aggrandizements"] = [["Type": "WFPropertyVariableAggrandizement", "PropertyName": name]]
        return text(label, textToken(token(value)))
    }

    private static func condition(_ label: String, _ source: Node, _ value: Any, mode: Int = 4) -> Node {
        action("is.workflow.actions.conditional", label, [
            "GroupingIdentifier": uid(label + "-group"),
            "WFControlFlowMode": 0,
            "WFInput": ["Type": "Variable", "Variable": source] as Node,
            "WFCondition": mode,
            "WFConditionalActionString": value
        ])
    }

    private static func otherwise(_ label: String) -> Node {
        action("is.workflow.actions.conditional", label + "-else",
               ["GroupingIdentifier": uid(label + "-group"), "WFControlFlowMode": 1])
    }

    private static func end(_ label: String) -> Node {
        action("is.workflow.actions.conditional", label + "-end",
               ["GroupingIdentifier": uid(label + "-group"), "WFControlFlowMode": 2])
    }

    private static func action(_ identifier: String, _ label: String, _ parameters: Node) -> Node {
        var all = parameters
        all["UUID"] = uid(label)
        return ["WFWorkflowActionIdentifier": identifier, "WFWorkflowActionParameters": all]
    }

    private static func reference(_ label: String) -> Node {
        ["Type": "ActionOutput", "OutputUUID": uid(label), "OutputName": label]
    }

    private static func output(_ label: String) -> Node {
        token(reference(label))
    }

    private static func token(_ value: Node) -> Node {
        ["Value": value, "WFSerializationType": "WFTextTokenAttachment"]
    }

    private static func textToken(_ attachment: Node) -> Node {
        [
            "WFSerializationType": "WFTextTokenString",
            "Value": ["string": "\u{FFFC}", "attachmentsByRange": ["{0, 1}": attachment["Value"] ?? [:]]] as Node
        ]
    }

    /// A name-based (version 5 layout) identifier, so the same label always yields the same action UUID.
    private static func uid(_ label: String) -> String {
        var bytes = Array(Insecure.SHA1.hash(data: Data(("cobblesmith/notes-bridge/v1/" + label).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let hex = bytes.map { String(format: "%02X", $0) }.joined()
        let cuts = [0, 8, 12, 16, 20, 32]
        return zip(cuts, cuts.dropFirst()).map { start, finish in
            String(hex[hex.index(hex.startIndex, offsetBy: start)..<hex.index(hex.startIndex, offsetBy: finish)])
        }.joined(separator: "-")
    }
}
