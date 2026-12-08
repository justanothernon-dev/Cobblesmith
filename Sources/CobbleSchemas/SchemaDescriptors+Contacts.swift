import Foundation
import SmithCore

extension SchemaCatalog {
    // MARK: - Contacts Schemas

    static func contactsSchema(verb: String, view: OutputView) -> JSONValue {
        let item: JSONValue
        switch verb {
        case "find":
            item = contactsCardSchema(view: view)
        case "get":
            item = contactsCardSchema(view: view, extended: true)
        case "duplicates":
            item = contactsDuplicateGroupSchema()
        case "update":
            let card = contactsCardSchema(view: .full, extended: true)
            item = contactsObject([
                "id": SchemaBuilder.string(), "changedFields": SchemaBuilder.array(items: SchemaBuilder.string()),
                "before": card, "after": card
            ], required: ["id", "changedFields", "before", "after"])
        case "delete":
            item = contactsObject([
                "id": SchemaBuilder.string(), "displayName": SchemaBuilder.string(),
                "deleted": SchemaBuilder.boolean("Whether deletion was verified.")
            ], required: ["id", "displayName", "deleted"])
        default: // create
            item = contactsCardSchema(view: .full, extended: true)
        }
        let extras = verb == "duplicates" ? ["cardsScanned": SchemaBuilder.integer("Contact Cards scanned.")] : [:]
        return SchemaBuilder.listResponse(
            id: "contacts.\(verb)",
            title: "cobble contacts \(verb) Output",
            description: "Contact Cards, duplicate groups, or Write Receipts for cobble contacts \(verb).",
            outcomeExtras: extras,
            item: item
        )
    }

    private static func contactsCardSchema(view: OutputView, extended: Bool = false) -> JSONValue {
        let string = SchemaBuilder.string()
        let labeledValue = contactsObject(
            ["label": string, "value": string],
            required: ["value"]
        )
        let phone = contactsObject(
            [
                "label": string,
                "normalized": SchemaBuilder.string("Normalized phone Handle."),
                "value": SchemaBuilder.string(view == .full
                    ? "Raw phone text when present."
                    : "Raw phone text when it differs from the normalized Handle.")
            ],
            required: ["normalized"]
        )
        var properties: [String: JSONValue] = [
            "id": string,
            "displayName": string,
            "nickname": string,
            "organizationName": string,
            "phones": SchemaBuilder.array(items: phone, defaultEmpty: true),
            "emails": SchemaBuilder.array(items: labeledValue, defaultEmpty: true)
        ]
        if view == .full {
            properties["givenName"] = string
            properties["familyName"] = string
            if extended {
                properties.merge(contactsExtendedCardProperties(labeledValue: labeledValue)) { _, extended in extended }
            }
        }
        return contactsObject(properties, required: ["id", "displayName"])
    }

    private static func contactsExtendedCardProperties(labeledValue: JSONValue) -> [String: JSONValue] {
        let string = SchemaBuilder.string()
        let address = contactsObject(
            [
                "label": string, "street": string, "city": string, "state": string, "postalCode": string,
                "country": string, "isoCountryCode": string, "subLocality": string, "subAdministrativeArea": string
            ]
        )
        let profile = contactsObject(["label": string, "service": string, "username": string, "url": string])
        return [
            "middleName": string,
            "namePrefix": string,
            "nameSuffix": string,
            "previousFamilyName": string,
            "departmentName": string,
            "jobTitle": string,
            "addresses": SchemaBuilder.array(items: address, defaultEmpty: true),
            "urls": SchemaBuilder.array(items: labeledValue, defaultEmpty: true),
            "birthday": string,
            "socialProfiles": SchemaBuilder.array(items: profile, defaultEmpty: true),
            "relations": SchemaBuilder.array(items: labeledValue, defaultEmpty: true),
            "groups": SchemaBuilder.array(items: string, defaultEmpty: true),
            "note": string
        ]
    }

    private static func contactsDuplicateGroupSchema() -> JSONValue {
        let member = contactsObject(
            ["id": SchemaBuilder.string(), "displayName": SchemaBuilder.string()],
            required: ["id", "displayName"]
        )
        return contactsObject(
            [
                "handle": SchemaBuilder.string(),
                "kind": SchemaBuilder.string(enumValues: ["phone", "email"]),
                "contacts": SchemaBuilder.array(items: member)
            ],
            required: ["handle", "kind", "contacts"]
        )
    }

    private static func contactsObject(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        SchemaBuilder.object(properties: properties, required: required, additionalProperties: .bool(false))
    }
}
