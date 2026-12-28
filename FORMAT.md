# Discussion format

A discussion consists of a directory containing one file per message.
Anyone with access to the directory can read the discussion and append a reply using ordinary file operations.
No Emacs process, assistant API or database is required.

Keeping messages in separate, immutable files means two participants can write replies concurrently
 without editing the same document.
The directory has a stable identity independent of its title.

## Directory layout

```text
discussions/
  e535c2a3-8de1-4f52-bafb-7d57049bf3e0/
    title
    20250102-105000.alex.org
    20250102-111100.casey.org
    20250102-112000.alex.status.org
    diagram.png
  design-review -> e535c2a3-8de1-4f52-bafb-7d57049bf3e0
```

Create a directory with a lowercase UUIDv4 name for a new discussion.
A `title` file is optional; if present, it contains a nonempty single-line title.
Without a title, a reader can use the first 30 words of the opening message.

A human-readable alias can be a relative symbolic link directly to the UUID directory.
A reader should ignore aliases when enumerating discussions,
 and should not treat a renamed title as a new thread.
Attachments can live in the thread directory and be referenced by relative file links.

## Message files

A message is a regular file named `YYYYMMDD-HHMMSS.author.org` or `YYYYMMDD-HHMMSS.author.md`.
Use a valid local timestamp in the time-zone convention shared by the participants.
The author ID consists of letters, digits, underscores and hyphens.
It need not be the display name.

Read messages in lexicographic filename order.
The timestamp is the primary ordering key;
 simultaneous external writers may use the same timestamp and are then ordered by the rest of the filename.

A message has an optional metadata block, followed by a blank line and its body.
The body is Org or Markdown according to the filename extension.

```org
#+AUTHOR: Casey Example
#+WAITING_ON: Alex

I would show the date in a tooltip.
Would that be enough?
```

Recognized metadata keys:

| Key | Meaning |
| --- | --- |
| `AUTHOR` | Display name; defaults to the author ID from the filename. |
| `WAITING_ON` | Optional name of the participant expected to respond next. |
| `STATE` | Optional explicit state: `ACTIVE`, `DONE` or `WAIT-YOU`. |

A blank line ends the metadata block.
If the body starts with a recognized metadata keyword, leave a blank line before it.
A normal Org keyword such as `#+BEGIN_SRC` also ends the header.

Use `WAITING_ON` to indicate a recipient rather than using `WAIT-YOU` in a shared discussion,
 since the latter refers to the reader.
If no recipient is specified, assistant-inbox treats a message by another author as waiting on the local user.

## Appending a message

1. Locate the UUID directory and read the existing turns.
2. Choose an author ID and timestamp such that the new filename sorts after the existing filenames.
   If the latest turn is ahead of the local clock, start from its timestamp rather than incrementing one second at a time from now.
3. Write the complete message to a temporary file in the same directory, then close it.
4. Publish the completed file under the new name with an atomic, exclusive operation
   (for example, create a hard link and remove the temporary filename).
   If the destination already exists, recompute an unused filename and retry.

Never overwrite an earlier turn or expose a partially written message.
No change to the thread title or local read state is required when appending a message.

## Closing a discussion

Append a status-only file named `YYYYMMDD-HHMMSS.author.status.org`:

```org
#+AUTHOR: Alex
#+STATE: DONE
```

Use `ACTIVE` to reopen the discussion explicitly.
A subsequent normal message also reopens it.
Status turns contain metadata only, not a message body,
 and do not make a read discussion unread.

## Local state

Read markers are local to the reader, not part of the shared conversation.
Assistant-inbox defaults to `.assistant-inbox-state.eld` in the discussion root;
 configure a separate local state file for a shared directory.
Do not update this file when appending messages from another tool.

Only share a discussion directory with people and agents you trust.
Its contents may be read by all participants;
 treat links and executable Org source blocks from other participants accordingly.

## Legacy format

Date-slug directories such as `20250102-design-review` are also supported.
They may have an `opening.org` or `opening.md` preceding the timestamped turns.
The opening's `#+TITLE`, or the first Markdown heading, supplies a title if there is no `title` file.
A legacy discussion can be read and extended without migration.

## Validation

The read-only linter checks thread IDs, direct relative UUID aliases,
 filenames and timestamps, metadata, and status turns.

```sh
emacs --batch -Q -L . -l assistant-inbox-lint.el \
  --eval '(assistant-inbox-lint-batch "/path/to/discussions")'
```

Run the command from the package checkout.
It exits nonzero on errors; in Emacs use `M-x assistant-inbox-lint`.
See [sample-threads](sample-threads/) for working examples.
