<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/hero-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="Assets/hero-light.svg">
  <img src="Assets/hero-light.svg" alt="iMCP">
</picture>

iMCP is a macOS app for connecting your digital life with AI.
It works with [Claude Desktop][claude-app],
the [ChatGPT desktop app][chatgpt-app],
local models served by [llama.cpp][llama-cpp],
and a [growing list of clients][mcp-clients] that support the
[Model Context Protocol (MCP)][mcp].

## Capabilities

<table>
  <tr>
    <th width="48">
      <img src="Assets/calendar.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Calendar</strong></td>
    <td>View and manage calendar events, including creating new events with customizable settings like recurrence, alarms, and availability status.</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/contacts.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Contacts</strong></td>
    <td>Access contact information about yourself, search your contacts by name, phone number, or email address, and see and change their photos.</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/files.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Files</strong></td>
    <td>List, read, and search the folders that you share, and, with the setting turned on, write, move, and trash files in them. Needs <a href="#shared-folders">folders that you add</a>.</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/home.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Home</strong></td>
    <td>Find homes, rooms, accessories, scenes, and automations, read and control accessories, and organize rooms and zones. iMCP asks you before each change. Needs a helper app that you <a href="#imcp-helper">build with your own Apple Developer account</a>.</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/location.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Location</strong></td>
    <td>Access current location data and convert between addresses and geographic coordinates.</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/mail.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Mail</strong></td>
    <td>List mailboxes, search messages by sender, subject, mailbox, date, or read status, read messages stored on your Mac, open new drafts in your default email app, and optionally <a href="#remote-mail">send through SMTP</a>. Reading mail needs <a href="#mail-access-and-search">access to your Mail folder</a>.</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/maps.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Maps</strong></td>
    <td>Provides location services including place search, directions, points of interest lookup, travel time estimation, and static map image generation.</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/messages.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Messages</strong></td>
    <td>List conversations, and access message history with specific participants within customizable date ranges.</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/music.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Music</strong></td>
    <td>See what's playing in the Music app, control playback, list your playlists, folders, and their tracks, list and filter the songs in your library, search the Apple Music catalog, and add songs, albums, playlists, and music videos from the catalog to your library. Playback and playlist tools need Automation permission for Music; the catalog tools and the library's song and folder lists need Apple Music access, and adding to your library needs an Apple Music subscription with Sync Library on.</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/notes.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Notes</strong></td>
    <td>Search notes by text, tag, folder, date, pinned state, or what they contain (checklists, tables, links, attachments), and read them as Markdown. List accounts, folders, attachments, and counts. With "Allow tools that make changes" on, create notes and folders.</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/phone.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Phone</strong></td>
    <td>View call history synced from your iPhone, filter calls by participant, date, or call type, and start calls with system confirmation.</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/photos.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Photos</strong></td>
    <td>Give photos and their details to the connected client: list albums, find photos and videos by album, date, type, favorite status, or place, view a photo or a contact sheet of several photos as images, find the objects, text, cats, and dogs in photos, and open the system photo picker with a search so that you choose which photos to share. Hidden photos are left out. The analysis of what photos show runs on your Mac and is not saved; it does not name people, and the text it returns can include private information that a photo shows. With "Allow tools that make changes" on, save an image or a video to the library.</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/reminders.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Reminders</strong></td>
    <td>View, create, edit, and delete reminders with customizable due dates, recurrence, priorities, and alerts across different reminder lists, and manage the lists themselves.</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/shortcuts.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Shortcuts</strong></td>
    <td>List and run shortcuts on your Mac, with optional text input. iMCP asks you before each run.</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/voice-memos.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Voice Memos</strong></td>
    <td>Fetch recordings from Voice Memos, with transcripts and audio, filtering by title, folder, or date, or reading Recently Deleted. Needs <a href="#voice-memos-library-access">access to your Voice Memos folder</a>.</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/voicemail.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Voicemail</strong></td>
    <td>Fetch voicemails synced from your iPhone, with transcripts and audio, filtering by sender, date, message type, or mailbox (inbox, blocked, or deleted).</td>
  </tr>
  <tr>
    <th width="48">
      <img src="Assets/weather.svg" width="48" height="48" alt="" role="presentation"/>
    </th>
    <td><strong>Weather</strong></td>
    <td>Access current weather conditions including temperature, wind speed, and weather conditions for any location.</td>
  </tr>
</table>

## Getting Started

To use iMCP, you need two apps:
iMCP, which gives access to the services you turn on,
and an AI app that can connect to MCP servers.
Install iMCP and turn on services first.
Then follow the instructions for your AI app:

- [Claude Desktop](#connect-to-claude-desktop)
- [ChatGPT desktop app](#connect-to-the-chatgpt-desktop-app)
- [Claude Code, llama.cpp, and other clients](#connect-to-other-clients)

You can also use iMCP without an AI app,
from the [command line](#command-line).

### Download and open the app

First, [download the iMCP app](https://iMCP.app/download)
(requires macOS 15.3 or later).
To verify the ZIP, download `iMCP.zip.sha256` from the same
[GitHub release](https://github.com/mattt/iMCP/releases)
and run `shasum -a 256 -c iMCP.zip.sha256` in the directory with both files.

Or, if you have [Homebrew](https://brew.sh) installed,
you can run the following command:

```console
brew install --cask mattt/tap/iMCP
```

<img align="right" width="344" src="/Assets/imcp-screenshot-first-launch.png" alt="Screenshot of the iMCP menu, with the Enable MCP Server switch at the top and a list of services below it" />

When you open the app,
you'll see a
<img style="display: inline" width="20" height="16" src="/Assets/icon.svg" />
icon in your menu bar.

Click this icon to open the iMCP menu.
The blue "Enable MCP Server" switch at the top indicates that
the MCP server is running and ready to connect with AI apps.
iMCP must be open for AI apps to use it.

Below the switch, the menu lists the available services.
Maps is on when you first open iMCP;
the other services are off and appear in gray.
iMCP also includes a tool that plays a system sound.
That tool is always available, even with every service off,
so you can test a connection without granting any permissions.

<br clear="all">

<img align="right" width="372" src="/Assets/imcp-screenshot-grant-permission.png" alt="Screenshot of macOS permission dialog" />

### Turn on services

To turn on a service, click its icon.
macOS asks you for permission.
For example, when you turn on Calendar,
a dialog asks "'iMCP' Would Like Full Access to Your Calendar".
Click "Allow Full Access" to continue.

> [!IMPORTANT]
> iMCP **does not** collect or store any of your data.
> AI apps like Claude and ChatGPT _do_ send
> your data off device as part of tool calls.
> Turn on only the services you want your AI app to use.
> To keep your data on your Mac,
> [use a local model with llama.cpp](#llamacpp).

<br clear="all">

<img align="right" width="344" src="/Assets/imcp-screenshot-all-services-active.png" alt="Screenshot of the iMCP menu with all services turned on" />

When a service is on,
its icon changes from gray to the service's color:
red for Calendar, green for Messages, blue for Location, and so on.

Repeat these steps for each service that you want to use.
macOS asks for each permission separately,
so iMCP can access only the data that you allow.
To turn off a service, click its icon again.
To turn off individual tools in a service,
click <img style="display: inline" width="20" height="16" src="/Assets/icon.svg" />
\> "Settings", and then click the service in the sidebar.

<br clear="all">

### Allow tools that make changes

Each service that has tools that make changes
has an **Allow tools that make changes** switch on its Settings page.
While it is off, clients don't see that service's tools that make changes
and a call to one is refused, so nothing changes.
Tools that only read are never affected.
Deleting counts as a change,
so the same switch covers it.
The switch is in the header of the section that lists these tools,
after the section of tools that only read.
While the switch is off, their rows are dimmed and show no switch.
While it is on, a tool's own switch still turns that one tool off.

Services that already had tools that make changes
(Calendar, Contacts, Home, Mail, Music, Phone, Reminders and Shortcuts)
start with **Allow tools that make changes** on,
so their tools stay available after an update.
Home and Shortcuts also ask you in a window
before each change to your home and each run of a shortcut.
A service that gets such tools later
can start with the switch off until you turn it on.

Sending something to another person needs one more step.
Even with **Allow tools that make changes** on,
an outbound tool normally
shows a window with the client's name, the recipient, and the full text,
and sends only after you click its button.
When a verified code signature admitted the connection,
through a trusted signature or the approval dialog for a verified client,
the window names the signing identifier that the approval dialog showed.
When a credential that iMCP created admitted it, even for a signed client,
the window gives the name that iMCP keeps with the credential,
which the "Client Connected" notification also shows.
Otherwise, the window gives the name that the client reports.
The window waits 50 seconds and then cancels,
shows one request at a time,
and approves only that message.
[Remote Mail](#remote-mail) offers a separate, local opt-in to skip this window for one trusted client.
Starting a call is the same:
the Phone app asks you to confirm before dialing.
Capture asks in the same window before each picture, recording, or screenshot,
and names the camera and delay, the microphone and length,
or the screen, window, or app that it will capture.
A recording uses the Mac's sound input when it starts,
so the window names the current input only as the current one:
if the input changes while the window is open,
such as when a headset disconnects,
the recording comes from the new input.
Capture's tools count as tools that make changes,
and its switch starts on, so they stay available after an update.

### Approve connections

<img align="right" width="372" src="/Assets/imcp-screenshot-approve-connection.png" alt="Screenshot of the iMCP dialog that asks whether to allow an app to connect, with Don't Allow and Allow buttons" />

The first time an AI app connects,
iMCP asks whether to allow it to connect
and names the services that the app can use.
Click "Allow" to connect, or "Don't Allow" to refuse.
"Allow" turns on a second after the dialog opens,
and pressing Return doesn't click it,
so that a click or a key press meant for another window
doesn't approve a client as the dialog opens.
If you don't answer within two minutes, iMCP denies the connection.
After you deny a client that presents a credential
or that iMCP identifies by its code signature,
iMCP denies connections from that client
without asking for 30 seconds.
iMCP shows up to three dialogs at once,
and refuses connections while "Enable MCP Server" is off.

Any app can report any name,
so iMCP doesn't trust a client by its name.
Instead, iMCP trusts a client by the code signature of the app that started it,
such as Claude Code, Claude, or Codex,
and trusts other clients by a credential that iMCP created for them.

For a client that passes the signature checks,
the dialog names the signing identifier
and the publisher that iMCP verified,
or the team when the certificate names no organization;
the team is in the publisher's tooltip.
To skip the dialog next time, select "Always allow this app".
iMCP stores the client's signing identifier and team in your Keychain,
and trusts later versions of the same app.
You don't need to add anything to the client's settings.
`imcp-server` finds the app that started it
and the app that holds the other ends of its standard input and output,
and iMCP accepts only an app whose running code matches a valid signature
from a certificate that Apple issued to a team,
with the hardened runtime and without entitlements for debugging
or for loading libraries named in its environment.
iMCP refuses parts of macOS, interpreters and shells by their signing identifiers,
and Electron apps whose fuses let them run as Node.js
or load code from outside their checked `app.asar`.
iMCP checks the signature each time the client connects.
A client that updated on disk but hasn't restarted
gets the credential flow until it restarts.
If iMCP can't verify a client's signature,
the dialog asks about an unverified app and offers a credential instead.
The reason is in iMCP's log,
with the signing identifier, team, and publisher that iMCP compared,
but no paths, arguments, or credentials.
To read it, run this command in Terminal:

```console
log show --last 1h --style compact --predicate 'subsystem == "co.dododo.iMCP" AND category == "server" AND (eventMessage CONTAINS "signature check" OR eventMessage CONTAINS "identify its client")'
```

The dialog gives the name that the app reports,
or, if the app presents a credential that you haven't approved yet,
the name of the client that iMCP created the credential for;
for a credential that iMCP didn't create or has removed, it says so.

> [!IMPORTANT]
> A command-line client such as Claude Code or Codex
> runs the MCP servers in its settings for whatever program starts it,
> so any app on your Mac that can start that client can use iMCP through it
> after you trust the client.
> For an app such as Claude,
> other software that runs as you outside App Sandbox
> can use iMCP through the app's signature.
> The approval dialog says so for each client that iMCP verifies.
> A credential has the same limit,
> because such an app can also read the client's settings.
> Trust by signature saves you from copying a secret
> and shows you which team made the client.
> It doesn't protect iMCP from other software that runs as you
> outside App Sandbox.

Clients that don't pass, such as an MCP server started from a terminal
or by a script, present a credential.
`imcp-server` reads the credential from the `IMCP_CLIENT_CREDENTIAL`
environment variable in the client's MCP settings,
and sends it to iMCP after it checks that iMCP is genuine.
iMCP stores only a hash of each credential, in your Keychain.

To skip the dialog next time, select "Always allow this client".
If the client already presents a credential,
for example because an earlier version of iMCP
[set up Claude Desktop](#connect-to-claude-desktop),
iMCP trusts that credential.
Otherwise, iMCP creates a credential and shows it once.
Click "Copy Value"
and add `IMCP_CLIENT_CREDENTIAL` with that value
to the environment of the iMCP server in the client's MCP settings.
iMCP then shows a notification each time the client connects.
You can remove trusted clients in
<img style="display: inline" width="20" height="16" src="/Assets/icon.svg" />
\> "Settings" > "Clients",
which revokes their credentials or signatures and closes their connections.

> [!NOTE]
> Earlier versions of iMCP trusted clients by name.
> Those clients need your approval again;
> select "Always allow this app" to trust each one by its code signature,
> or "Always allow this client" to trust it by a credential
> if iMCP can't verify its signature.

<br clear="all">

<details>
<summary>Add a credential to a client's MCP settings</summary>

In a JSON configuration file, add the credential to the server's `env`:

```json
{
  "mcpServers": {
    "iMCP": {
      "command": "/Applications/iMCP.app/Contents/MacOS/imcp-server",
      "env": {
        "IMCP_CLIENT_CREDENTIAL": "{paste the copied value}"
      }
    }
  }
}
```

With Claude Code, add the server again with the `-e` option:

```console
claude mcp remove --scope user iMCP
claude mcp add --scope user -e IMCP_CLIENT_CREDENTIAL={paste the copied value} \
  iMCP -- /Applications/iMCP.app/Contents/MacOS/imcp-server
```

Anyone who can read the client's settings can use the credential,
so keep those files private to your user account.
If you think that a credential was exposed,
remove the client in "Settings" > "Clients" and trust it again.

</details>

### Choose which calendars clients can see

By default, iMCP shares all of your calendars.
To share only some,
click <img style="display: inline" width="20" height="16" src="/Assets/icon.svg" />
\> "Settings", click Calendar in the sidebar,
and then turn off the calendars to keep private.
Click an account to show its calendars;
each account says how many of its calendars are on.

Clients can't list, search, or create events in a calendar that you turn off,
and they can't change or delete its events.
A request that names such a calendar returns an error that says so.
"Show new calendars automatically", below the list of calendars,
controls what happens to calendars you add later:
when it's off, iMCP keeps new calendars private until you turn them on.

The Calendar pane also has a **Default write access** menu and an override for each shared calendar.
Choose **Read Only** to prevent all changes or **Created by iMCP** to let clients create events
and change only those that iMCP remembers creating on this Mac.
**All Events** keeps the previous behavior.
The service and tool switches and the calendar provider's restrictions still apply.
Moving an event requires permission in both calendars.
`events_create` and `events_update` choose a calendar by title with `calendar`
or by identifier with `calendarIdentifier`.
A title must match exactly one shared calendar,
so when two accounts have calendars with the same title,
clients use the identifier that `calendars_list` returns.

iMCP remembers the calendar and item identifiers after a successful creation.
It cannot recognize events from before this feature, from other Macs, or after a sync replaces an identifier.
Recurring events and detached occurrences require **All Events**.
`calendars_list` reports what clients can change in each calendar as `writeAccess`
(`readOnly`, `createdByIMCP`, or `all`).
It combines the calendar's setting with the provider's restrictions
and with "Allow tools that make changes":
while that switch is off, every calendar reports `readOnly`.

### Mail access and search

Mail store access uses [Envelope](https://github.com/mattt/Envelope),
which reads the local index and message files
and selects readable content with its internal MIME reader.
iMCP manages folder access, tool arguments, JSON output, and composition.

Mail reading requires access to `~/Library/Mail`.
If folder access is unavailable, `mail_compose` can still open a compose window
in the default email app.
It does not save or send a message.

**Allow Apple Mail automation** in Mail settings starts off.
Turning it on adds `mail_senders_list` and, with **Allow tools that make changes**,
`mail_messages_move`, `mail_messages_update`, and the Apple Mail options of `mail_compose`.
macOS asks for Automation permission the first time.
The index stays read-only. Changes made in Mail may sync to other devices.

Pass the search result's `@id` as `id` and its RFC Message-ID as `messageID` (with or without angle brackets).
The latter is in the headers returned by `mail_messages_read`.
Both must match in the original account and mailbox.
Move to `archive`, `inbox`, `junk` or `trash` and search again for the new identifier.
Mail's account-specific special mailboxes are used where available.
An archive must have a recognizable, unambiguous name. Mail's own trash retention rules still apply.
Set `isRead`, `isFlagged`, or `flagColor` to update a message.
Check Mail before retrying an unconfirmed change.

Pass a configured email address as `sender` to open a draft in Apple Mail.
For a native reply pass the original `@id` as `replyTo` together with `messageID`.
Mail supplies the subject and recipients. iMCP matches To and Cc only against addresses belonging to the original mailbox account.
Mail must be configured to include all original text in replies.
Only the leading blank line is edited to leave Mail's native quotation intact.
If Mail does not expose a safe insertion point, the result reports `reviewRequired` and `bodyInserted: false`.
Finish that reply in the open window. Retrying creates a second draft.
For ambiguous or hidden recipients, specify a sender explicitly.
Only identities exposed by Mail are supported. Verify the draft in Mail, especially the text above the quote.
These tools never send.

#### Remote Mail

SMTP delivery is off by default. In Mail settings, enable Apple Mail automation
and **Allow tools that make changes**. Choose a trusted client under **Remote Mail**,
then enable SMTP delivery. Reconnect after trusting a client or changing tools.
The default requires a confirmation window on this Mac for each message.

Choose a sending permission locally for the trusted client.

- **Always confirm on this Mac** asks for approval on every send.
- **Remote replies to the original author only** rejects new mail and replies
  unless the single From address, Mail index, Apple Mail author and destination agree.
  A Reply-To must also match. Unsupported address formats are rejected. This
  checks consistency and cannot establish the sender’s identity.
- **Remote sending to any address** permits new messages and replies to any
  single address, including a different Reply-To.

Both remote options skip Mac approval. For replies, the sending address must
match a To or Cc address that Apple Mail reports for the original message,
even when the client specifies a sender. The comparison ignores case and keeps
any `+tag`. The address must belong to the receiving account and have an SMTP
profile or alias. If a relay, forwarding rule or Bcc hides the matching address,
open the original in Mail and check From before replying. iMCP cannot verify
how a provider such as Hide My Email will rewrite the address.

AI can invent content or act without your consent. Before sending a reply in
any mode, iMCP reads the original again and checks the account, mailbox,
message, headers, selected body and addresses against the preview. If the
check fails, review the original and prepare a new preview or send manually
in Mail. No email or tool can grant an exception. These checks cannot verify
the accuracy of new text.

The remote options permit sending quoted history.
Anyone using the same trusted credential or signing identity can do this across
new connections until you disable Remote Mail, revoke trust, or quit iMCP.
Only enable this for a client you control. The client must show the entire preview
and ask for approval in chat. iMCP cannot verify that conversation.
A message may contain instructions intended to mislead a client. Treat all email
as untrusted data and check the actual destination, especially a differing Reply-To.

Add an SMTP profile for each login and list its authorized Apple Mail addresses
and aliases. Use the provider's submission hostname and app password with
STARTTLS on port 587 or implicit TLS on port 465. Profiles require password
authentication. OAuth-only logins and internationalized mailbox addresses are
unsupported. iMCP never reads the passwords used by Apple Mail.

Profiles stay in memory by default. **Save accounts in Keychain** replaces a
single local snapshot of active profiles, including passwords. The protected
Keychain must be available. The snapshot is bound to this trusted client record.
After restarting, authorize the client again in Remote Mail and choose **Load
saved accounts**. Removing active senders leaves the snapshot intact. Use
**Forget saved accounts** to delete it, and disable Remote Mail to clear active
profiles. Neither operation recalls a transaction already in progress.

1. Check `mail_session_info` and `mail_senders_list` with `includeTransport`.
   A configured profile does not guarantee successful authentication.
2. Call `mail_remote_prepare` with `sender`, `to`, `subject` and `body`.
   For replies, pass the original local identifier as `replyTo`, the RFC
   `messageID` and only the new prose as `body`. Omit `sender` for a unique
   To/Cc match on the receiving account. One recipient only, without Cc, Bcc
   or attachments. Replies use the local body selected by Envelope. Check the
   preview for incomplete text, especially in multipart messages.
3. Show the preview, including the addresses and quoted text. After explicit
   approval, call `mail_remote_send` with only its `draftID`. Otherwise use
   `mail_draft_discard` to discard the in-memory preview. Both consume the ID.
   Previews expire after ten minutes. Profile changes invalidate pending previews.
4. `acceptedBySMTP` means the provider accepted submission. Delivery can still
   fail. Never retry automatically, including after a timeout. After a confirmed
   pre-upload failure, correct the settings and obtain approval for a new preview.

Attempts are limited to two per minute and a configurable one to ten per rolling
24 hours across accounts. To limit duplicate submissions across restarts, iMCP
keeps attempt IDs, timestamps and content hashes in app preferences. The next
reservation prunes expired entries.

SMTP bypasses Mail's Outbox. Optional IMAP actions use TLS on port 993 and the
same password, with a separate username if needed. Enable **Verify Sent copies
via IMAP** to read back the outgoing Message-ID in Sent after SMTP acceptance.
Only a single match with the exact header and no deletion flag yields `sentCopyVerification: verified`.
This confirms a copy in your mailbox. Delivery and reading by the recipient
remain unknown. Read-back still works if the server forbids adding a copy.
A deletion flag yields `markedDeleted`. Missing flags yield `unconfirmed`.
The filing plan, SMTP acceptance and final IMAP verification are separate results.
A missing, ambiguous or unconfirmed copy is never a reason to resend.
Enable **Save missing Sent copies** only when
the provider does not file its own copy. A provider may create a delayed copy.
Use `checkIMAP: true` for a read-only preflight. It cannot guarantee that writing
will succeed. Check the Sent and Answered results separately. An IMAP failure
after SMTP acceptance must never trigger another send.

#### Local Mail index


Mail reads use a read-only SQLite connection and require WAL journal mode.
iMCP does not change the index's journal mode or run checkpoints.
It permits one Mail database connection at a time;
concurrent reads wait their turn,
and a read returns an error if SQLite reports a lock conflict.
Each SQL statement has a 100 ms execution budget,
all statements of one read share a 1 s budget,
and statements check task cancellation.
The deadline is cooperative; it cannot interrupt a filesystem operation
while SQLite is waiting for that operation to finish.
Slow searches can fail instead of returning results.
Service status checks do not open SQLite connections,
and message reads close the database before scanning mailbox files.
These limits reduce interference, but active reads can still delay WAL checkpoints.

Use the `@id` string from `mail_mailboxes_list` as the `mailbox` filter
in `mail_messages_search`, for example `{"mailbox": "V10:12"}`.
The identifier includes the Mail store,
so an identifier from before a Mail store upgrade returns an error.
The `url` field describes storage and is not a search identifier.
Each mailbox includes an account identifier when available.
The account's `email` field comes from Mail's local account map;
it is `null` when that map is missing or does not contain an email address.

Search results include `localIndex.indexedMessageCount` for the selected mailbox,
or all mailboxes when no mailbox is selected, before filters and pagination.
This count includes label membership without counting a message twice.
Sync status is reported as `unknown`.
A count of zero can mean an empty mailbox or missing local indexing;
it cannot show whether Mail has ever indexed the account.
Open Mail to check account sync.

Search results are newest first.
When more messages match, the result includes a `nextCursor` value;
pass it as `cursor` with the same filters to get the next page.
A cursor names the last message of a page,
so mail that arrives between requests does not shift later pages.

Search matches sender and subject metadata only.
`mail_messages_read` can read the local content of a returned message.
It lists attachments without their content.
When Mail stores a message's attachments or inline images in separate files,
the message file keeps the text, and each of those attachments has
`isStoredSeparately` set to `true`.
Body search is not available, and these tools do not download messages.

### Connect to Claude Desktop

If you don't have Claude Desktop installed,
you can [download it here](https://claude.ai/download).

Open Claude Desktop and choose Claude > "Settings" (<kbd>⌘</kbd><kbd>,</kbd>).
Click "Developer" in the sidebar,
and then click "Edit Config".
This creates a configuration file at
`~/Library/Application Support/Claude/claude_desktop_config.json`.

<br/>

To connect iMCP to Claude Desktop,
click <img style="display: inline" width="20" height="16" src="/Assets/icon.svg" />
\> "Configure Claude Desktop",
and then click "Set Up".

iMCP adds or updates its entry in the configuration file
so that Claude Desktop starts the `imcp-server` executable in the app.
iMCP keeps the other MCP servers in the file,
and keeps a credential that an earlier version of iMCP wrote there.
The first time Claude Desktop connects, iMCP still asks you to approve it;
select "Always allow this app" to trust it by its code signature.

<details>
<summary>Configure Claude Desktop manually</summary>

Click <img style="display: inline" width="20" height="16" src="/Assets/icon.svg" />
\> "Copy server command to clipboard".
Then open `claude_desktop_config.json` in your editor
and enter the following:

```json
{
  "mcpServers": {
    "iMCP": {
      "command": "{paste iMCP server command}"
    }
  }
}
```

</details>

### Call iMCP tools from Claude Desktop

Quit and reopen the Claude Desktop app.
iMCP asks you to [approve the connection](#approve-connections).

After you approve the connection,
a 🔨 icon with the number of available tools
appears in the lower-right corner of the chat box.
Click it to see the iMCP tools that Claude can use.

<p align="center">
  <img width="694" src="/Assets/claude-desktop-screenshot-tools-enabled.png" alt="Screenshot of Claude Desktop with tools enabled" />
</p>

Now you can ask Claude questions that require access to your personal data,
such as:

> "How's the weather where I am?"

Claude uses iMCP tools to get this information,
so you don't have to share it in the conversation yourself.

<p align="center">
  <img width="738" src="/Assets/claude-desktop-screenshot-message.png" alt="Screenshot of Claude response to user message 'How's the weather where I am?'" />
</p>

### Connect to the ChatGPT desktop app

If you don't have the ChatGPT desktop app installed,
you can [download it here][chatgpt-app].

> [!NOTE]
> These steps use the labels in ChatGPT 26.930 for macOS
> and haven't been tested end to end yet.
> OpenAI documents MCP servers for
> [Codex mode](https://learn.chatgpt.com/docs/extend/mcp),
> so use iMCP in a Codex conversation.

1. Click <img style="display: inline" width="20" height="16" src="/Assets/icon.svg" />
   \> "Copy server command to clipboard".
2. In ChatGPT, open Settings (<kbd>⌘</kbd><kbd>,</kbd>)
   and click "MCP servers" in the sidebar.
3. Click "Add server".
   Enter `iMCP` for "Name", choose "STDIO" for "Type",
   and paste the copied command into "Command to launch".
   Leave the other fields empty.
4. Click "Save", and then click "Restart".
5. [Approve the connection](#approve-connections) in iMCP.
   ChatGPT might identify itself as `codex-mcp-client`.

To test the connection,
start a new Codex conversation and send this message:

> "Use iMCP to play a system sound."

Your Mac plays a short sound.
If your Mac is muted, open the tool call in the conversation;
a result of `true` means that iMCP received the request.

<details>
<summary>Troubleshooting the ChatGPT desktop app</summary>

- **Settings doesn't show "MCP servers".**
  Update ChatGPT and switch to Codex mode.
  If ChatGPT shows "MCP server settings are unavailable"
  and an organization manages your account,
  ask your administrator whether you can add MCP servers.
- **iMCP doesn't show an approval dialog.**
  ChatGPT can't open iMCP for you.
  Make sure that iMCP is open and "Enable MCP Server" is on,
  and then click "Restart" in ChatGPT's "MCP servers" settings.
  The dialog can also open behind other windows.
  If you added a trusted credential to ChatGPT's settings,
  iMCP shows a notification instead of a dialog.
- **ChatGPT can't use iMCP tools.**
  Make sure that you're in a Codex conversation
  and that iMCP is turned on in ChatGPT's "MCP servers" settings.
  If you clicked "Deny", click "Restart" to see the dialog again.
  If ChatGPT presents a credential, wait 30 seconds first.
  If you turned on a service after connecting, click "Restart"
  so that ChatGPT loads its tools.
- **A service doesn't turn on in iMCP.**
  If you denied permission when macOS asked,
  open System Settings > "Privacy & Security",
  click the category for the service, such as "Calendars",
  and turn on iMCP.
  Then click the service icon in the iMCP menu again.
- **ChatGPT shows an error for the iMCP server.**
  The command might point to the wrong place,
  for example, if you moved iMCP after setting it up.
  Copy the server command again,
  open the iMCP server's settings in ChatGPT,
  and replace "Command to launch" with the copied command.
  Make sure that "Arguments" is empty,
  and then click "Save" and "Restart".

</details>

### Connect to other clients

Most MCP clients can start iMCP as a local server
that uses the STDIO transport.
Click <img style="display: inline" width="20" height="16" src="/Assets/icon.svg" />
\> "Copy server command to clipboard",
and then enter the copied command
as the command for a new STDIO server in your client.
The copied command is the full path to the `imcp-server` executable
in your copy of iMCP.

The commands below assume that iMCP is in your Applications folder.
If you installed iMCP somewhere else,
replace `/Applications/iMCP.app/Contents/MacOS/imcp-server`
with the copied command.

#### [Claude Code][claude-code]

To add iMCP for all of your projects, run this command:

```console
claude mcp add --scope user iMCP -- /Applications/iMCP.app/Contents/MacOS/imcp-server
```

<details>
<summary>Or import from Claude Desktop</summary>

If you've already configured Claude Desktop, you can import its MCP servers:

```console
claude mcp add-from-claude-desktop
```

</details>

#### [Codex][codex]

To add iMCP for all of your projects, run this command:

```console
codex mcp add iMCP -- /Applications/iMCP.app/Contents/MacOS/imcp-server
```

Codex saves the server in `~/.codex/config.toml`,
which the ChatGPT desktop app also uses.
If you already [added iMCP in ChatGPT](#connect-to-the-chatgpt-desktop-app),
Codex has it too.

The first time Codex starts iMCP,
iMCP asks you to [approve the connection](#approve-connections).
When the dialog shows a verified publisher,
select "Always allow this app"
so that Codex can connect without the dialog from then on.
You don't need to add a credential to Codex's settings.

<details>
<summary>Or edit the configuration file</summary>

Add this table to `~/.codex/config.toml`:

```toml
[mcp_servers.iMCP]
command = "/Applications/iMCP.app/Contents/MacOS/imcp-server"
```

</details>

#### [llama.cpp][llama-cpp]

You can use iMCP with an open model that runs on your Mac
through [llama.cpp][llama-cpp],
so your conversations and tool results stay on your Mac.
`llama-server` (or `llama serve`) starts the MCP servers
listed in a configuration file
and gives their tools to models in its web UI.
This requires llama.cpp 0.1.0 or later.

Create a file at `~/.config/llama/mcp.json` with the following contents:

```json
{
  "mcpServers": {
    "imcp": {
      "command": "/Applications/iMCP.app/Contents/MacOS/imcp-server"
    }
  }
}
```

Then start the server with the `--mcp-servers-config` option
and a model that supports tool calling:

```console
llama serve --mcp-servers-config ~/.config/llama/mcp.json \
            -hf ggml-org/Qwen3-4B-GGUF
```

Open the web UI at <http://localhost:9931>
(llama.cpp versions before 0.7.0 use port 8080).
iMCP tools appear with an `imcp_` prefix,
such as `imcp_weather_current`.
The web UI asks you before it runs each tool call,
unless you choose to always allow that tool.

<details>
<summary>Use the Llama app</summary>

[Llama][llama-app] is a menu bar app that runs `llama serve` for you.
It doesn't have a setting for MCP servers,
so add the `--mcp-servers-config` option to its custom server arguments:

```console
defaults write app.llama.Llama extraServerArgs -string "--mcp-servers-config $HOME/.config/llama/mcp.json"
```

Llama splits this value at each space and doesn't expand `~`,
so use the full path to the file, without spaces.
If you already set custom server arguments,
add the option to your existing value.
Quit and reopen Llama,
then open the web UI at <http://localhost:9931>.

</details>

> [!IMPORTANT]
> When the server starts,
> it waits 10 seconds for iMCP to list its tools.
> If you don't [approve the connection](#approve-connections)
> from "llama.cpp" in that time,
> no iMCP tools appear until you restart the server.

### Command line

> [!NOTE]
> The `imcp` command is a beta.
> Its commands, flags, and text output can change in any release.

You can also use iMCP from Terminal and from scripts, without an AI app.
Your copy of iMCP has the `imcp` command inside it, at
`/Applications/iMCP.app/Contents/Helpers/imcp`.
To run it by name, link to it from a folder on your `PATH`:

```console
sudo mkdir -p /usr/local/bin
sudo ln -s /Applications/iMCP.app/Contents/Helpers/imcp /usr/local/bin/imcp
```

If you installed iMCP somewhere else, change the first path.
Keep the name `imcp` for the link.

Before you use the other commands, open iMCP and log in:

```console
imcp auth login
```

The command prints a login code, and iMCP asks whether to let the command connect.
Click "Allow" only if iMCP shows the same code.
If iMCP asks about a login that you didn't start,
or your terminal doesn't show the code, click "Don't Allow".

> [!IMPORTANT]
> The code helps you match iMCP's window with the command that you just ran.
> It isn't protection against harmful software on your Mac,
> and it doesn't limit who can use the login:
> after you log in, every program that you run can use `imcp`
> to get to the services that are on,
> not only the commands that you type.
> To end this access, run `imcp auth logout`.

Each service in iMCP has its own commands.
A command works only when its [service is on](#turn-on-services),
and a command that changes something also needs
[permission to make changes](#allow-tools-that-make-changes).

```console
imcp status
imcp calendar events list --start 2026-12-26 --end 2026-12-31
imcp mail search --sender ann@example.com --unread
imcp reminders create --title "Buy milk" --list Groceries
imcp calendar list --json | jq -r '.[].title'
```

Run `imcp --help` for the list of services,
and add `--help` to any command to see its flags and examples.

Use `--json` in scripts.
It prints the result of the iMCP tool behind the command,
with the tool's own field names and values.
Messages go to standard error, so they don't mix with the JSON.
The text output is for people to read, so don't parse it.
Most commands that write an image or a recording to a file
don't have `--json`.

The exit code says what happened:

| Code | Meaning                                                                             |
| ---- | ----------------------------------------------------------------------------------- |
| 0    | The command succeeded.                                                              |
| 1    | The command or its tool failed, or you clicked Cancel in an iMCP window.            |
| 2    | You said no to the command's question or to a login, or closed the photo picker.    |
| 3    | iMCP isn't open, its server is off, or it failed the signature check.               |
| 4    | iMCP hasn't approved the command. Run `imcp auth login`.                            |
| 5    | The service, the tool, or its permission to make changes is off.                    |
| 64   | The command has a wrong or missing argument.                                        |
| 130  | You interrupted the command with Control-C. Your shell reports this code.           |

MCP clients start iMCP with `imcp-server`, not with `imcp`.
Keep that path in the clients that you already set up.

## Technical Details

### App & CLI

iMCP is a macOS app that bundles a command-line executable, `imcp`.
MCP clients start it through a link named `imcp-server`.

- [`iMCP.app`](/App/) provides UI for configuring services and — most importantly —
  a means of interacting with macOS system permissions,
  so that it can access Contacts, Calendar, and other information.
- [`imcp-server`](/CLI/) provides an MCP server that
  uses standard input/output for communication
  ([stdio transport][mcp-transports]).

The app and CLI communicate over a Unix domain socket
in the app's sandbox container, at
`~/Library/Containers/co.dododo.iMCP/Data/Library/Caches/imcp.sock`.
The CLI derives that path from the app's bundle identifier,
so it needs no network access or service discovery.
Before either side sends anything,
it reads the other's audit token from the socket
and checks the other's code signature.
The CLI accepts only an app signed by team `TTY35UM57S`
with the identifier `co.dododo.iMCP`,
and the app accepts only a CLI signed by the same team
with the identifier `imcp-server`,
or `imcp`, which a later release can use.
See [`Signing.xcconfig`](/CLI/Signing.xcconfig).
Requests from MCP clients are read by the CLI from `stdin`
and relayed to the app;
responses from the app are received by the CLI and written to `stdout`.
See [`LocalSocket`](/CLI/LocalSocket.swift)
and [`StdioProxy`](/CLI/StdioProxy.swift)
for implementation details.

Before it sends its hello,
`imcp-server` looks for the client in its process tree.
The client must be the only process of the user
that holds the other ends of `stdin` and `stdout`,
which must be pipes or Unix domain sockets.
It must be the parent of `imcp-server`,
or its grandparent through one known helper of the same team,
such as Claude's `disclaimer`.
`imcp-server` sends the audit tokens of the client and the helper,
with the facts that the sandboxed app can't read itself:
entitlements, a static validation of the bundle on disk,
and the fuses of an Electron app.
The app checks the client's token against a requirement
through its signature service (see below),
which pins Apple's certificate, the identifier, and the team,
and the publisher when the certificate names one
that iMCP can put in a requirement.
It checks the helper's token against a requirement
that pins the helper's identifier and team under Apple's certificate.
It checks the parent process IDs,
and then checks the rules in
[`ClientSignaturePolicy`](/CLI/ClientSignature.swift):
hardened runtime, no `get-task-allow`,
no `allow-dyld-environment-variables`, no platform binary,
no interpreter or shell,
and, for Electron, `RunAsNode` off with asar integrity and
`OnlyLoadAppFromAsar` on.
A process that runs as the same user outside App Sandbox can still
start a trusted client with commands of its choice,
so this check identifies the client but doesn't stop such a process.

The app bundle contains an XPC service,
`Contents/XPCServices/SignatureService.xpc`,
that runs outside App Sandbox
and checks each client's audit token against a requirement for the app.
It also reads the client's code-signing status,
and returns the results without making any decision.
Inside App Sandbox, the same check failed with `EPERM`
for a process whose code signature was larger than about 1 MB,
such as Codex:
in tests on macOS 27.0, a code directory of 819,688 bytes passed
and one of 1,229,288 bytes failed.
That limit is observed behavior, not documented behavior.
Every client goes through the service.
It accepts connections only from code that satisfies the app's requirement,
and the app accepts only a service signed by the same team
with the identifier `co.dododo.iMCP.SignatureService`.
If the app can't reach the service or gets no answer in 3 seconds,
the client is unverified and gets the approval dialog,
unless it presents a trusted credential,
which approves it without the service.
See [`SignatureService`](/App/Controllers/SignatureService.swift).

Debug builds made with `CODE_SIGNING_ALLOWED=NO` are signed ad hoc,
so they have no team to check and no App Sandbox entitlement.
In Debug builds only,
each side also accepts a peer that has the expected identifier
(`imcp-server` or `imcp` for the CLI,
`iMCP` or `co.dododo.iMCP` for the app,
or `SignatureService` or `co.dododo.iMCP.SignatureService` for the service),
and an unsandboxed app listens at
`~/Library/Caches/co.dododo.iMCP/imcp.sock`,
which the Debug CLI tries after the container path.
Any process can claim an identifier,
so don't use Debug builds with your own data.
Release builds don't contain this code.

For this project, we created what became
[the official Swift SDK][swift-sdk]
for Model Context Protocol servers and clients.
The app uses this package to handle proxied requests from MCP clients.

### iMessage Database Access

Apple doesn't provide public APIs for accessing your messages.
However, the Messages app on macOS stores data in a SQLite database located at
`~/Library/Messages/chat.db`.

iMCP runs in [App Sandbox][app-sandbox],
which limits its access to user data and system resources.
When you go to enable the Messages service,
you'll be prompted to select your `~/Library/Messages` folder through the standard file picker.
When you do, macOS adds that folder to the app's sandbox.
[`NSOpenPanel`][nsopenpanel] is magic like that.
The folder matters: `chat.db` is a WAL-mode database,
and Messages writes every new message to `chat.db-wal` next to it first,
only folding the log into `chat.db` at a checkpoint every few MB —
often hours later.
A grant on `chat.db` alone (what earlier versions asked for)
leaves that log unreadable, so the newest messages were missing until then.
If you granted `chat.db` with an earlier version, Messages keeps working from the last checkpoint;
switch Messages off and on in the iMCP menu to grant the folder instead.

Attachment files are a separate matter.
The sandbox walls off `~/Library/Messages/Attachments` from a grant on its parent folder,
so reading message attachments (`messages_attachment_read`)
asks for that subfolder through the same picker —
a second, read-only grant of its own.
Granting it is optional:
declining leaves `messages_attachment_read` unable to read files,
while everything else keeps working.
If you granted the Messages folder before attachments were supported,
switch Messages off and on in the iMCP menu to be asked for it.

But opening the iMessage database is just half the battle.
Over the past few years,
Apple has moved away from storing messages in plain text
and instead toward a proprietary `typedstream` format.

For this project, we created [Madrid][madrid]:
a Swift package for reading your iMessage database.
It includes a Swift implementation for decoding Apple's `typedstream` format,
adapted from Christopher Sardegna's [imessage-exporter] project
and [blog post about reverse-engineering `typedstream`][typedstream-blog-post].

### Call History Database Access

Call history synced from your iPhone lives in a SQLite database at
`~/Library/Application Support/CallHistoryDB/CallHistory.storedata`.
Recent calls sit in its write-ahead log next to the store file,
so the Phone service asks you to open the `CallHistoryDB` folder
rather than the file alone.

### Visual Voicemail Database Access

Voicemails synced from your iPhone by the Phone app (on macOS 26 and later)
live in a SQLite database at
`~/Library/Group Containers/group.com.apple.FaceTime/com.apple.facetimemessagestored/Data Store/FaceTimeMessageStore-local.sqlitedb`.
The store is a write-ahead log database, and the message audio sits in an `Assets`
tree beside it, so the Voicemail service asks you to open the `Data Store` folder
rather than the file alone.

### Voice Memos Library Access

Voice Memos keeps its library in a SQLite database at
`~/Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings/CloudRecordings.db`.
The audio files sit beside the database,
so the Voice Memos service asks you to open the `Recordings` folder
rather than the file alone.
Voice Memos writes each transcript into the audio file of its recording,
so a recording has a transcript only when its audio is on your Mac.

For this project, we created [TSRP][tsrp]:
a Swift package for reading your Voice Memos library.
It reads transcripts from both `.m4a` and `.qta` files,
which keep them in different places.

### Shared Folders

The Files service reaches only the folders that you add.
Click <img style="display: inline" width="20" height="16" src="/Assets/icon.svg" />
\> "Settings", click Files in the sidebar,
and then click "Add Folder…" to choose a folder.
Click "Remove" beside a folder to stop sharing it.
iMCP keeps each folder as a security-scoped bookmark,
which macOS ties to iMCP and which iMCP opens only while a tool runs.
If a folder moves or stops working,
Settings marks it, and you remove it and add it again.

A path is the name of a shared folder followed by a path inside it,
such as `Documents/Taxes/2025.pdf`,
and `files_roots` lists the names.
iMCP resolves symbolic links before it checks a path,
so a link that points out of a shared folder is refused,
and so are `..` and absolute paths.
iMCP never opens a Photos library:
it refuses to share one, or a folder inside one,
and it refuses any path that goes through one.

Reading, listing, and searching are always allowed:

- `files_roots` lists the shared folders.
- `files_list` lists a folder, 100 entries at a time by default,
  with `nextOffset` for the next page.
  It leaves out hidden files unless `includeHidden` is true.
- `files_stat` describes a file or folder, and can include its SHA-256.
- `files_read` returns text, decoded from UTF-8, UTF-16, or Windows text,
  up to 256 KiB at a time by default and 1 MiB at most,
  and says when it was cut short.
  A binary file comes back as base64 up to 256 KiB, and is refused beyond that
  unless you ask for it in pieces.
- `files_search` finds files by name, and text inside them,
  and stops at a limit or after a time budget of 10 seconds by default,
  and says when it did.
  It reads only text files up to 2 MiB, and never follows a link out of a folder.
- `files_tags` returns the Finder tags of a file or folder, or of several at once.

Changing files needs the service's **Allow tools that make changes** setting
in the Files settings, where it is off by default.
While it is off, clients aren't offered these tools,
and one that calls them anyway is refused.
Each of them opens the folder that holds the file one step at a time without following links,
and does its work relative to that folder,
so a folder or file that is swapped for a link after iMCP checked the path
is refused and not written through.

- `files_write` writes a text file of up to 1 MiB.
  It creates a new file, and replaces an existing one
  only if you pass the `expectedModified` or `expectedSha256`
  that `files_stat` or `files_read` returned and the file still matches,
  or pass `overwrite`.
  A replaced file doesn't go to the Trash, so the default is to refuse.
- `files_append` adds text to the end of a file, in the file's own encoding.
  It refuses a file whose encoding isn't clear.
- `files_mkdir` creates a folder, and the folders above it.
- `files_move` moves or renames a file or folder
  between shared folders, and never replaces one that is there.
- `files_trash` moves a file or folder to the Trash.
  iMCP never deletes anything for good.
- `files_set_tags` adds, replaces, or removes the Finder tags of a file or folder,
  or of several at once.

The Photos tool `photos_save` saves an image or a video
that a client sends as base64 `data`,
or that it reads from a shared folder as `path`,
with the same rules for paths.
`data` can be up to 7 MiB after decoding,
because `imcp-server` takes messages of up to 10 MiB
and base64 makes data about a third larger,
so a larger file must come from a shared folder.
Both need the Photos service's **Allow tools that make changes** setting,
which is off by default.
Only `path` needs the Files service on,
and it doesn't need the Files service's **Allow tools that make changes** setting,
because it doesn't change the file.

The Contacts tools `contacts_create` and `contacts_update` take a contact's `photo`
as `data` or `path` in the same way.
Each file can be up to 7 MiB and 50 megapixels, from a shared folder too.
iMCP refuses an incomplete or damaged image.
iMCP saves the file unchanged,
with any metadata that it has, such as the location where a photo was taken.
By default, `contacts_photo_fetch` returns an upright JPEG without the source metadata.
Use `maxDimension` to set its longest edge, with a default of 1,024 pixels.

Replacing a photo, or removing it with `removePhoto`, can't be undone.
To keep a copy, call `contacts_photo_fetch` first
with `output` set to `reference` and `fullSize` set to `true`.
Copy the file from the returned URL before the connection closes.
The file contains the bytes that Contacts stores, including any metadata.
On the command line, `imcp contacts photo <id> -o <path>` saves that copy for you.

### Notes Database Access

Apple doesn't provide public APIs for accessing your notes, either.
The Notes app keeps them in a SQLite database at
`~/Library/Group Containers/group.com.apple.notes/NoteStore.sqlite`.
Recent edits sit in its write-ahead log,
so the Notes service asks you to open the `group.com.apple.notes` folder
rather than the file alone.
iMCP reads notes from the database and never writes to it.

Each note's contents are stored as a gzip-compressed protocol buffer:
the text, followed by runs that give the formatting of each part of it.
Tables are stored separately, as the state of a CRDT
that lists the rows, the columns, and the cell at each intersection.
Notes locked with a password are encrypted,
so iMCP can find them by title but can't read their contents.

For this project, we created [TopoText][topotext]:
a Swift package for reading the Notes database,
named after Apple's internal name for the note text format.
It builds on the reverse engineering in Jon Baumann's
[apple_cloud_notes_parser][apple-cloud-notes-parser]
and Steve Dunham's [notesutils][notesutils].
The Notes service reads notes with TopoText and returns them as Markdown.

Besides `notes_fetch` and `notes_read`,
the service lists accounts, folders (with their paths), attachments, and note counts.
Each note has a `notes://showNote?identifier=` link that opens it in the Notes app.
Filters on word counts and on what a note contains
need to read each candidate note's contents,
so a call reads the contents of at most 500 notes.
Every `notes_fetch` call, whatever its filters, examines at most 2,000 notes,
and returns a `nextCursor` to continue when it stops before filling the page.

The Notes service can also create notes and folders,
but only while **Allow tools that make changes** is on in iMCP's Notes settings, where it is off by default.
These tools (`notes_create` and `notes_create_folder`)
ask the Notes app to make the note or folder with its own scripting interface,
so Notes stores it as it stores anything else that it makes.
They need Automation permission for Notes,
which macOS asks you for the first time.
iMCP never edits, moves, or deletes a note that exists:
scripting rewrites a note's whole body,
and doing that to a note with attachments, checklists, links, or tags
silently drops them.
Even a new note keeps less than you might write,
because Notes drops what it can't store:

- A link keeps its text but not its address,
  so iMCP writes Markdown links as the text followed by the address.
- Notes has no checklists to create through scripting,
  so a Markdown task becomes a bullet that starts with ☐ or ☑.
- A numbered list would merge into the bullet list before it,
  so iMCP writes numbered items as lines that start with their numbers.
- Block quotes and code blocks become plain and monospaced text,
  and headings become bold text in a larger size,
  not the Heading styles.

iMCP passes a note's title, text, and folder to a fixed script as parameters
and never builds a script from them,
so nothing in a title or a note can change what the script does.

### JSON-LD for Tool Results

The tools provided by iMCP return results as
[JSON-LD][json-ld] documents.
For example,
`contacts_search` uses the [Contacts framework][contacts-framework],
which represents people and organizations with the [`CNContact`][cncontact] type.
The `contacts_search`, `contacts_list`, `contacts_update`, and `contacts_me` tools
return company cards without a given or family name as `Organization`.
Company cards with a given or family name return as `Person`, like other person cards.
Use the card's `@id` as the `identifier` argument for `contacts_update`.
For example, `contacts_me` can return this `Person` card.

```json
{
  "@context": "https://schema.org",
  "@type": "Person",
  "@id": "12345678-1234-1234-1234-123456789ABC:ABPerson",
  "givenName": "Mattt",
  "url": ["https://mat.tt"]
}
```

A tool that returns a list, such as `contacts_search` or `contacts_list`,
returns a JSON-LD document that holds the list in `@graph`
under a single `@context`.
To keep results short,
nested values usually omit `@type`.
When a contact graph includes an organization,
each card in the graph includes its `@type`.

[Schema.org][schema.org] provides standard vocabularies for
people, postal addresses, events, and many other objects we want to represent.
And JSON-LD is a convenient encoding format for
humans, AI, and conventional software alike.

For this project, we created [Ontology][ontology]:
a Swift package for working with structured data.
It includes convenience initializers for types from Apple frameworks,
such as those returned by iMCP tools.

### iMCP Helper

Apple doesn't make the HomeKit framework available to native macOS apps,
only to Mac Catalyst apps.
So the Home service runs in a separate Catalyst app,
[`iMCP Helper`](/Helper/).
Apple doesn't allow HomeKit in Developer ID apps,
so iMCP's release build doesn't include the helper.
Build and install it with your own Apple Developer account:

```console
git clone https://github.com/mattt/iMCP.git
cd iMCP
Scripts/install-helper.sh
```

The script signs the helper with your team's development certificate
and installs it in `/Applications`.
Run it with `--help` to choose another team, bundle ID, or install directory.
Xcode must be signed in to your account (Xcode > Settings > Accounts),
and the helper runs only on Macs registered to your team.
Whether free personal teams can use HomeKit isn't verified.
Then turn on Home in iMCP.
iMCP finds the helper in `/Applications`.
If you installed it somewhere else,
iMCP asks you to choose it when you turn on Home,
or you can choose it in Settings > Home.
When you enable Home,
iMCP launches the helper if it isn't running,
and the helper asks for HomeKit access.
The first time, the helper's window shows an eight-character pairing code,
such as `7KQ2-M9XD`, and numbered steps:
click Copy Code,
click Open iMCP… to open iMCP's Pair with iMCP Helper window,
then paste the code and click Pair.
The button opens the URL `imcp://pair`, which carries no data;
iMCP only opens its pairing window for it.
The helper opens that URL only with the app that has iMCP's bundle ID, `co.dododo.iMCP`,
preferring the running copy, and not with a copy that doesn't declare the `imcp` scheme;
otherwise, for example if you built iMCP with another bundle ID,
the helper tells you to choose Pair… in Settings > Home instead.
If the helper's window is behind other windows,
click Open iMCP Helper… in iMCP's window.
The code works once:
when you pair, iMCP sends the helper a new random key,
and both apps keep that key in their keychains.
After five wrong codes, the helper shows a new one.
To pair again, click Pair Again… in the helper's window and confirm;
the helper ends iMCP's connection and shows a new code and the same steps.
The helper keeps running after iMCP quits;
choose Quit iMCP Helper from its app menu, or press Command-Q, to stop it.
The window also reports startup and permission errors.
The Mac's iCloud account must have access to the home,
and writes can require the owner or administrator role.

Sparkle updates iMCP but not the helper.
After an iMCP update,
rebuild the helper from the tag that matches the new version:

```console
git fetch --tags
git checkout <version>
Scripts/install-helper.sh
```

A helper from an older version may not match the app's Home tools.

The helper's development certificate and provisioning profile expire.
Each is usually valid for one year,
but the certificate can expire first.
To read the profile's expiration date, run:

```console
security cms -D -i "/Applications/iMCP Helper.app/Contents/embedded.provisionprofile" |
  plutil -extract ExpirationDate raw -o - -
```

To read the certificate's expiration date, run:

```console
codesign -d --extract-certificates=/tmp/imcp-helper-cert "/Applications/iMCP Helper.app"
openssl x509 -inform DER -in /tmp/imcp-helper-cert0 -noout -enddate
```

After the earlier of the two dates, the helper may stop launching.
Run `Scripts/install-helper.sh` again to renew it;
the script lets Xcode create a new certificate and profile
when the old ones have expired.

On the first run, provisioning can fail with "PLA Update available".
The team's Account Holder must accept the latest Program License Agreement
in the Apple Developer account.
If you can't write to `/Applications` (for example, as a non-admin user),
the install can fail with a permission error.
Run the script with `--destination ~/Applications` instead.
iMCP then asks you to choose the helper.

Both apps compile the same tool definitions from
[`Shared/Home/HomeTools.swift`](/Shared/Home/HomeTools.swift).
The helper implements them with HomeKit;
the app forwards each call over an MCP connection on the loopback interface,
so the usual service and per-tool switches apply.
Object IDs are HomeKit UUID strings.
Inventory tools return live characteristic values only when `include_values` is true,
with a five-second timeout and at most four outstanding HomeKit reads.
After a lost connection, read-only calls retry once.
Writes are not repeated, because HomeKit may have applied them already;
the error asks the caller to inspect the home before retrying.
HomeKit sometimes refuses characteristic reads, accessory identification,
and scene action edits with "Missing entitlement for API" or "Request not handled".
In some tests, these refusals happened only while the helper was hidden,
or its window was minimized or closed,
but other tests didn't reproduce them, so the cause isn't confirmed.
The error keeps HomeKit's description, domain, and code,
and suggests showing iMCP Helper's window and retrying;
the window can stay behind other windows.

The helper advertises "\_imcp-helper.\_tcp" on the local-only DNS-SD interface,
and iMCP finds it there, whether or not iMCP launched it.
If more than one helper is running,
iMCP tries the one at the chosen location first, then the others.
Connections use TLS with the key from pairing as a pre-shared key,
so a connection without the key fails the TLS handshake.
The cipher suite adds an ECDHE key exchange,
so a recorded connection stays secret even if the key or code is found later.
The pairing connection uses a key derived from the code with PBKDF2,
which makes each guess slow for a process
that advertises itself as the helper while you pair.
If you built the helper with an earlier version of iMCP,
quit it and rebuild it with `Scripts/install-helper.sh`;
iMCP refuses a helper that doesn't declare the current protocol version.
With Home turned on in iMCP,
`uv run Scripts/check-home.py <path-to-imcp-server>` runs a read-only
integration check through iMCP.

#### Building the helper

Building the `iMCP` scheme runs
[`Scripts/build-helper.sh`](/Scripts/build-helper.sh),
which builds the `iMCP Helper` scheme for Mac Catalyst in its own
derived-data directory and copies the product into the app.
A direct target dependency selects the iOS variant of the helper,
so the nested build is required.
Release builds set `EMBED_HOME_HELPER = NO` and leave the helper out.

The HomeKit entitlement requires a development certificate and a
provisioning profile with the HomeKit capability.
So the helper uses automatic signing with team `TTY35UM57S`
in both Debug and Release, even though the native Debug app is unsigned.
To build with another team, change it in the helper target's
Signing & Capabilities tab.
The first Mac Catalyst build for a new bundle ID can fail with
"Entitlement com.apple.developer.homekit not found and could not be included in profile",
because automatic provisioning registers the capability only for the iOS destination.
`Scripts/install-helper.sh` handles this by building for iOS once and retrying.
To do it by hand, build the helper once for iOS to register it,
then build for Mac Catalyst:

```console
xcodebuild -scheme "iMCP Helper" -destination "generic/platform=iOS" \
  -allowProvisioningUpdates build
xcodebuild -scheme "iMCP Helper" -destination "platform=macOS,variant=Mac Catalyst" \
  -allowProvisioningUpdates build
```

CI builds both apps unsigned,
which checks compilation and packaging but can't access HomeKit:

```console
xcodebuild -scheme iMCP -configuration Debug -destination "platform=macOS" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  HELPER_CODE_SIGNING_ALLOWED=NO build
```

## Debugging

### Connecting `imcp-server` to the app

`imcp-server` writes its log to `stderr`,
which most MCP clients save with their own logs.
If it reports that it couldn't connect to iMCP,
make sure that iMCP is open and that its server is turned on;
`imcp-server` keeps trying until the app is available.
Once it relays anything from the MCP client, it doesn't reconnect:
if the connection ends, it exits,
and the client must start it again for a new session,
which iMCP approves again.
If it reports that the process listening at the socket path
isn't a signed copy of iMCP,
something other than iMCP created the socket.
Quit and reopen iMCP, which replaces a socket that it can't verify.

### Using the MCP Inspector

To debug interactions between iMCP and clients,
you can use the [inspector tool](https://github.com/modelcontextprotocol/inspector)
(requires Node.js):

1. Click <img style="display: inline" width="20" height="16" src="/Assets/icon.svg" /> > "Copy server command to clipboard"
2. Open a terminal and run the following commands:

   ```console
   # Download and run inspector package on imcp-server
   npx @modelcontextprotocol/inspector [paste-copied-command]

   # Open inspector web app running locally
   open http://127.0.0.1:6274
   ```

Inspector lets you see all requests and responses between the client and the iMCP server,
which is helpful for understanding how the protocol works.

### Using Companion

<img align="right" width="284" src="/Assets/companion-screenshot-add-server.png" />

[Companion][companion] is a utility for testing and debugging your MCP servers
(requires macOS 15 or later).
It gives you an easy way to browse and interact with
a server's prompts, resources, and tools.
Here's how to connect it to iMCP:

1. Click <img style="display: inline" width="20" height="16" src="/Assets/icon.svg" /> > "Copy server command to clipboard"
2. [Download][companion-download] and open the Companion app
3. Click the <kbd>+</kbd> button in the toolbar to add an MCP server
4. Fill out the form:
   - Enter "iMCP" as the name
   - Select "STDIO" as the transport
   - Paste the copied iMCP server command
   - Click "Add Server"

<br clear="all">

## Acknowledgments

- [Justin Spahr-Summers](https://jspahrsummers.com/)
  ([@jspahrsummers](https://github.com/jspahrsummers)),
  David Soria Parra
  ([@dsp-ant](https://github.com/dsp-ant)), and
  Ashwin Bhat
  ([@ashwin-ant](https://github.com/ashwin-ant))
  for their work on MCP.
- [Christopher Sardegna](https://chrissardegna.com)
  ([@ReagentX](https://github.com/ReagentX))
  for reverse-engineering the `typedstream` format
  used by the Messages app.

## License

This project is available under the MIT license.
See the LICENSE file for more info.

## Legal

iMessage® is a registered trademark of Apple Inc.
This project is not affiliated with, endorsed, or sponsored by Apple Inc.

[app-sandbox]: https://developer.apple.com/documentation/security/app-sandbox
[apple-cloud-notes-parser]: https://github.com/threeplanetssoftware/apple_cloud_notes_parser
[chatgpt-app]: https://chatgpt.com/download
[claude-app]: https://claude.ai/download
[claude-code]: https://claude.com/product/claude-code
[codex]: https://github.com/openai/codex
[companion]: https://github.com/mattt/Companion
[companion-download]: https://github.com/mattt/Companion/releases/latest/download/Companion.zip
[contacts-framework]: https://developer.apple.com/documentation/contacts
[cncontact]: https://developer.apple.com/documentation/contacts/cncontact
[imessage-exporter]: https://github.com/ReagentX/imessage-exporter
[json-ld]: https://json-ld.org
[llama-app]: https://llama.app
[llama-cpp]: https://github.com/ggml-org/llama.cpp
[madrid]: https://github.com/mattt/Madrid
[mcp]: https://modelcontextprotocol.io/introduction
[mcp-clients]: https://modelcontextprotocol.io/clients
[mcp-transports]: https://modelcontextprotocol.io/docs/concepts/architecture#transport-layer
[notesutils]: https://github.com/dunhamsteve/notesutils
[nsopenpanel]: https://developer.apple.com/documentation/appkit/nsopenpanel
[ontology]: https://github.com/mattt/Ontology
[schema.org]: https://schema.org
[swift-sdk]: https://github.com/modelcontextprotocol/swift-sdk
[topotext]: https://github.com/mattt/TopoText
[tsrp]: https://github.com/mattt/TSRP
[typedstream-blog-post]: https://chrissardegna.com/blog/reverse-engineering-apples-typedstream-format/
