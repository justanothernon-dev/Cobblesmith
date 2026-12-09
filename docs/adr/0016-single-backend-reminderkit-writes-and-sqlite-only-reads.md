---
status: accepted
---

# Use ReminderKit for writes and SQLite for standard Reminders reads

Even a title-only EventKit create needed a private ReminderKit lookup to identify the saved **Reminder**. A second save for private fields could leave a partially updated record. The **Permission Host** will commit each mutation in one `REMSaveRequest` and verify the same native UUID in a newly opened `REMStore`. This supersedes [ADR 0008](./0008-split-reminders-between-sqlite-reads-and-eventkit-reminderkit-writes.md).

## Read and write boundaries

Standard reads use read-only SQLite snapshots under Full Disk Access. Missing access produces exit 4 because the former EventKit fallback could return an empty result for filters it could not evaluate. Recently Deleted and write-target resolution use `REMStore` under Reminders Full Access. EventKit handles the authorization check and interactive permission request.

A same-account move preserves the UUID of the **Reminder** and its open and completed **Subtasks**. List deletion uses the native Reminder List change item, which confines deletion to Reminders. A rejected save returns its native error. An acknowledged save followed by a failed verification produces an **Uncertain Write** with the affected UUID.

## Private API contract

`CRKSend` validates the selector and native argument and return types on the receiving object at call time. Before saving, each bridge also verifies the selectors needed to read back a **Reminder**. A broken readback getter can then fail before the write. Unrelated template and **Smart List** methods are checked when used. Doctor reports individual class and selector results from metadata without opening a store. The design records the verified selectors, their receiver classes, native type encodings and compact dispatch tokens on macOS 27.2.1. [Verified selector and type-encoding table](../redesign/cobble-reminders-pruning.md#verified-macos-2721-reminderkit-selector--type-encoding-table)

## Contract overrides

Charter rule 2 permits changing the single-consumer bridge and CLI contracts together with schemas, tests, and the **Shipped Skill** in the integration change. This retires EventKit identity aliases, limited-read fidelity and static doctor flags. Rule 9 removes write previews and the `--dry-run` flag. Destructive container operations retain explicit force checks and Apple Reminders provides Recently Deleted recovery. [Architecture Pruning Charter](../redesign/architecture-pruning-charter.md#shared-pruning-rules)
