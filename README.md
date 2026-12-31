# assistant-inbox

An inbox for discussions with LLM assistants.

This package provides a UI for viewing and replying to discussion threads.
The discussion posts are written in plaintext.
LLM agents can then separately read and reply to discussions.

This allows asynchronous discussions with LLM agents
 without being locked in to particular LLM providers.

![Emacs inbox and a discussion about Nickel for keyboard configuration, with three participants.](screenshots/assistant-inbox.png)

## Emacs Requirements

Requires Emacs 29 or newer with Org.
The package has been tested on Emacs 31.1.

- Evil bindings are enabled when Evil is loaded.
- The joined thread view optionally uses org-modern, olivetti and mixed-pitch.
- It hides source line numbers and displays the author of the turn at the top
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

To receive notifications for new unread turns, add a function to
 `assistant-inbox-new-turn-hook`.
It receives the thread and turn plists described by `assistant-inbox-read-thread`.
For example, on a D-Bus desktop with Emacs notification support:

```elisp
(require 'notifications)
(add-hook 'assistant-inbox-new-turn-hook
          (lambda (thread turn)
            (notifications-notify
             :title (plist-get thread :title)
             :body (format "New reply from %s" (plist-get turn :author)))))
```

Keep the inbox buffer open for file-watch updates (`assistant-inbox-auto-refresh`).
Manual refresh also detects new turns.
The initial scan establishes a baseline without notifying existing history;
 subsequent scans notify once per new unread message file from another author.
Status turns, edits to existing files and marking old messages unread do not notify.

Try the supplied sample discussions without changing your configuration:

```sh
emacs -Q -L . -l assistant-inbox.el \
  --eval '(setq assistant-inbox-user "Alex")' \
  --eval '(assistant-inbox "sample-threads")'
```

The supplied discussions are fictional examples about real projects and programming topics.
Copy them to a temporary directory if you intend to write replies.
Opening a discussion updates local read state, not its turns.

## Keys

| Inbox | Action |
| --- | --- |
| `n` / `p` | Next / previous discussion |
| `RET` | Open at first unread turn (newest if read), mark read |
| Single click | Select a discussion |
| Double click | Open the clicked discussion (same behavior as `RET`) |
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

See [Discussion format](FORMAT.md) for the file layout,
 metadata, ordering, and instructions for appending turns from other tools.

## Development

Run `just test` for strict byte compilation, ERT and the fixture linter.
An installed Evil on the load path enables the optional Evil test.
The tests use temporary directory copies.

Run `just screenshot` to save `screenshots/assistant-inbox-polished.png`.
The screenshot fixture requires org-modern (and its dependencies) on the load path,
 but the package itself does not.
Set `ASSISTANT_INBOX_SCREENSHOT_PACKAGES` to a colon-separated list of
 package directories if they are not already on the load path of `emacs -Q`.
For example, with org-modern 1.15 and Emacs 31:

```sh
ASSISTANT_INBOX_SCREENSHOT_PACKAGES=/path/to/org-modern just screenshot
```

The checked-in preview uses org-modern at
 [5133c3c](https://github.com/minad/org-modern/tree/5133c3ccbc494f51fd687a31166098f33d471c95).
It starts `emacs -Q` with this repository on the load path,
 copies `sample-threads` to a temporary directory,
 opens the inbox above the thread in one frame,
 and exports the frame after redisplay.
The temporary copy keeps read state out of the repository.
On builds with `x-export-frames` (Cairo) the frame is exported directly;
 on macOS NS builds it uses `screencapture -l` with
 `screenshots/window-id.swift` to look up the CoreGraphics window id
 (capture from a remote shell requires Screen Recording permission).
Pass a different path with `just screenshot screenshots/preview.png`.

Markdown is displayed verbatim in an Org example block.
