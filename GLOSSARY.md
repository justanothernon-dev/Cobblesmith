# GrannySwift

GrannySwift is an agent-first, Swift-first macOS integration layer for Apple apps and media, operating with System Integrity Protection enabled.

## Platform & Identity

**Contact Card**:
A saved person or organization record in Apple Contacts carrying display names and one or more **Handles**.
_Avoid_: Entry, profile

**Contact Resolution**:
Matching a **Handle** to a **Contact Card** display name, or matching a name query to candidate **Contact Cards** and their normalized **Handles**, without guessing when multiple cards match.
_Avoid_: Enrichment, fuzzy match

**Permission Host**:
The signed macOS application bundle that owns privacy approvals on behalf of `granny` so behavior does not depend on which terminal or agent launched the command.
_Avoid_: Wrapper app, daemon, Write host

**Shipped Skill**:
An agent skill that this repository distributes with `granny`, kept in `skills/` and installed beside the **Permission Host** so it always matches the installed binary. Opening this repository does not load it as a project skill.
_Avoid_: Project skill, bundled skill

## Messages

**Conversation**:
A one-to-one or group messaging channel in Apple Messages.
_Avoid_: Thread, chat, room

**Message**:
A single sent or received entry inside a **Conversation**.
_Avoid_: Text, item, row

**Turn**:
A contiguous sequence of **Messages** from one sender inside a **Conversation** with no intervening message from another sender.
_Avoid_: Burst, run, group

**Thread Root**:
The earliest **Message** that started a reply chain inside a **Conversation**; nested replies anchor to the **Thread Root**.
_Avoid_: Grandparent, master message

**Reaction**:
An emoji or standard tapback response attached to one specific **Message**.
_Avoid_: Tapback

**Handle**:
A raw phone number or email address used to address a person in Apple Messages before **Contact Resolution**.
_Avoid_: Address, raw sender

**Write Receipt**:
The structured evidence returned after a Messages write attempt, reporting whether the outcome was proven, left uncertain, or not sent.
_Avoid_: Confirmation, ack

**Uncertain Write**:
A write that reached Messages whose final state could not be proven cleanly (such as a timeout or a reply attached to the wrong **Thread Root**), which must be inspected before retrying.
_Avoid_: Failed send, retryable error

## Calendar

**Calendar Source**:
The backing account or store (such as iCloud, Google, or local Mac) that owns one or more **Calendars**, used to tell identically named **Calendars** apart.
_Avoid_: Provider, profile

**Calendar**:
A named collection of **Events** inside a **Calendar Source**.
_Avoid_: Account, list

**Event**:
A scheduled item on a **Calendar** with a start and end time or an all-day date range.
_Avoid_: Appointment, meeting, entry

**Occurrence**:
One concrete dated instance of a recurring **Event**, addressable on its own apart from the rest of its series.
_Avoid_: Instance, copy, slot
