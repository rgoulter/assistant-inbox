# assistant-inbox

Read and answer asynchronous discussions in Emacs.
Each discussion is a directory, and each turn is an independent file,
 so people and agents can append replies without a shared editor or service.
The package does not run LLMs or require an external service.

Requires Emacs 29 or newer with Org.
The package has been tested on Emacs 31.1; support for earlier versions
 is not yet verified by CI.
Evil bindings are enabled when Evil is loaded.
The joined thread view optionally uses org-modern, olivetti and mixed-pitch.
It hides source line numbers and displays the author of the turn at the top
 of the visible window in a sticky header.

## Configure

Clone or copy this directory onto the Emacs load path.
For example, in Doom's config:

```elisp
(add-to-list 'load-path "~/src/assistant-inbox")
(require 'assistant-inbox)
(setq assistant-inbox-directory "~/discussions/"
      assistant-inbox-user "Alex"
      assistant-inbox-state-file
      "~/.local/state/assistant-inbox/read-state.eld")
```

To assign distinct author colours, optionally set `assistant-inbox-author-faces`
 to an alist of author names and faces.
For example:

```elisp
(setq assistant-inbox-author-faces
      '(("Alex" . assistant-inbox-author-2)
        ("Morgan" . assistant-inbox-author-1)
        ("Casey" . assistant-inbox-author-3)))
```

Run `M-x assistant-inbox`.
A different discussion directory can be passed to the Lisp command;
 its data format does not depend on the enclosing repository.
Set `assistant-inbox-state-file` to a local file outside a shared directory
 when several people or machines use the same discussion files.

Try the supplied sample discussions without changing your configuration:

```sh
emacs -Q -L . -l assistant-inbox.el \
  --eval '(setq assistant-inbox-user "Alex")' \
  --eval '(assistant-inbox "sample-threads")'
```

The sample files are fixtures; copy them to a temporary directory if you
 intend to write replies.
Opening a discussion updates local read state, not its turns.

## Keys

| Inbox | Action |
| --- | --- |
| `n` / `p` | Next / previous discussion |
| `RET` | Open and mark read |
| `r` | Reply |
| `N` | Start a new discussion in a blank composer |
| `t` | Set title and add a readable alias |
| `f` | Cycle all / waiting / unread / done |
| `a` | Mark done or reopen |
| `m` | Toggle read/unread |
| `L` | Lint discussion files |
| `g` | Refresh |

| Thread view | Action |
| --- | --- |
| `r` | Reply |
| `n` / `p` | Jump between turns |
| `TAB` | Fold/unfold Org headings |
| `t` | Set title |
| `i` | Toggle inline images |
| `g` | Refresh |
| `q` | Close window |

| Composer | Action |
| --- | --- |
| `C-c C-c` | Post |
| `C-c C-k` | Discard |
| `C-c C-w` | Set the recipient (optional) |

The composer contains only the message body.
Routing metadata is stored separately from the editable text and written
 into the turn file when posted.
The header line shows the selected recipient.

## On-disk format

```text
discussions/
  e535c2a3-8de1-4f52-bafb-7d57049bf3e0/
    title
    20261228-105000.alex.org
    20261228-111100.casey.org
    20261228-112000.alex.status.org
    diagram.png
  design-review -> e535c2a3-8de1-4f52-bafb-7d57049bf3e0
```

Directory names are UUIDv4 identities.
A title is optional: `title` is a single line of text, and without it the
 first 30 words of the first message serve as a display label.
A readable relative symlink can point directly to the canonical UUID directory;
 aliases aren't listed as duplicate discussions.
The title command leaves earlier aliases valid and adds a new one when necessary.

Legacy date-slug directories, with optional `opening.org` or `opening.md`,
 remain readable and writable.
Opening files may have `#+TITLE`, or a Markdown heading, as their title.
No migration of existing forum files is required.

### Appending a turn from any tool

Write a new regular file named `YYYYMMDD-HHMMSS.author.org` or `.md`;
 choose an unused timestamp that sorts after the existing turns.
Use the same local clock convention as the participants.
The filename provides the author ID (letters, digits, underscores or hyphens).
When composing in Emacs, the package derives the ID from the display name
 and records the display name in the AUTHOR header.
An optional leading metadata block can be followed by a blank line and the body:

```org
#+AUTHOR: Casey
#+WAITING_ON: Alex

Here is my observation. No need for Emacs or an agent runtime to append it.
```

Metadata keys:

- `AUTHOR`: optional display name; otherwise the filename author.
- `WAITING_ON`: optional recipient.
  Without it, a message from someone else is treated as waiting on you.
- `STATE`: optional `WAIT-YOU`, `ACTIVE` or `DONE`.
- `TITLE`: optional title in an opening file (legacy format).

A blank line after metadata ends the metadata block.
Do not modify earlier messages; write and close a temporary file in the same
 directory, then publish it under an unused turn filename without overwriting
 another writer's file.
A status-only turn uses `YYYYMMDD-HHMMSS.author.status.org` and requires
 `#+STATE: DONE` or `#+STATE: ACTIVE` (to reopen).
Status turns are not messages and do not mark a discussion unread.
A normal later message reopens the discussion.

Local read markers are independent of the messages.
By default they live in `.assistant-inbox-state.eld` at the root;
 configure an external local path if the root is shared.
Do not commit the file or depend on it when appending replies.

### Check the format

The linter validates thread IDs, direct relative UUID aliases, turn
 filenames and timestamps, duplicate or invalid metadata, and status turns.
Untitled UUID threads and metadata-free messages are valid.
It does not change any files.

```sh
emacs --batch -Q -L . -l assistant-inbox-lint.el \
  --eval '(assistant-inbox-lint-batch "/path/to/discussions")'
```

The command exits nonzero on errors; in Emacs use `M-x assistant-inbox-lint`.

## Development

Run `just test` for strict byte compilation, ERT and the fixture linter.
An installed Evil on the load path enables the optional Evil test.
The tests use temporary directory copies, not the original discussion files.

Current limits: timestamped turns sort by filename (same-second external
 writers sort by author); Markdown is displayed verbatim in an Org example
 block; recipient is optional; no LLM execution, command queue or remote
 synchronization is built in.
