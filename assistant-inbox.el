;;; assistant-inbox.el --- Email-like async inbox for assistant threads -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;; Author: Richard Goulter
;; Version: 0.2.0
;; Package-Requires: ((emacs "29.1"))
;; Keywords: outlines, convenience

;;; Commentary:

;; A portable viewer and composer for asynchronous assistant discussions.
;; Each thread is a UUID directory; each turn is an immutable Org or Markdown
;; file named YYYYMMDD-HHMMSS.AUTHOR.org (or .md).
;; Title is optional and stored in a separate single-line file;
;; the first message supplies a display label until one is set.
;; Optional readable symlinks point to canonical UUID directories.
;; Legacy date-slug threads with opening.org or opening.md remain readable.
;;
;; A turn may start with metadata (STATE, WAITING_ON, TITLE, AUTHOR),
;; followed by a blank line and the body.  The composer edits only the body.
;; Status turns use the .AUTHOR.status.org suffix and append a STATE.
;; The writer never overwrites an existing turn. Read markers are local.
;;
;; Entry point: M-x assistant-inbox. Lint: M-x assistant-inbox-lint.
;;
;;; Code:

(require 'org)
(require 'org-id)
(require 'tabulated-list)
(require 'filenotify)
(require 'subr-x)
(require 'seq)

(defgroup assistant-inbox nil
  "Email-like inbox for assistant threads stored as per-turn Org files."
  :group 'org
  :prefix "assistant-inbox-")

(defcustom assistant-inbox-directory "~/discussions/"
  "Root directory whose subdirectories are threads."
  :type 'directory)

(defcustom assistant-inbox-user nil
  "Display name used for turns you post and to decide what is waiting on you.
A filename-safe author ID is derived from this name.
Nil means the capitalized `user-login-name'."
  :type '(choice (const :tag "Login name" nil) string))

(defcustom assistant-inbox-state-file nil
  "File holding per-thread last-read markers.
Nil means .assistant-inbox-state.eld inside `assistant-inbox-directory'."
  :type '(choice (const :tag "Inside the inbox directory" nil) file))

(defcustom assistant-inbox-auto-refresh t
  "When non-nil, watch the inbox with filenotify and refresh on changes."
  :type 'boolean)

(defcustom assistant-inbox-refresh-delay 0.3
  "Seconds to wait after a file notification before refreshing."
  :type 'number)

(defcustom assistant-inbox-new-turn-hook nil
  "Abnormal hook run for each newly observed unread message from another author.
Each function receives two arguments: the thread plist and the turn plist.
The first inbox refresh establishes a baseline without running the hook.
Subsequent refreshes run it once per new message file, including manual
refreshes.  Status turns and the user's own replies are excluded."
  :type 'hook)

(defcustom assistant-inbox-reply-waiting-on ""
  "Default recipient of a new reply.
An empty string leaves routing unspecified.
Change the recipient in the composer with C-c C-w, outside the message body."
  :type 'string)

(defcustom assistant-inbox-author-faces nil
  "Explicit author colour faces, keyed by author name (case-insensitive).
Authors not listed here use a stable hash of their name."
  :type '(alist :key-type string :value-type face))

(defconst assistant-inbox--turn-regexp
  "\\`\\([0-9]\\{8\\}-[0-9]\\{6\\}\\)\\.\\([^./]+\\)\\(\\.status\\)?\\.\\(org\\|md\\)\\'"
  "Match a turn file name.
Group 1 is the timestamp, group 2 the author, group 3 is non-nil for a
status turn, and group 4 is the extension.")

(defconst assistant-inbox--filters '(all waiting unread done)
  "Filters cycled by `assistant-inbox-cycle-filter'.")

;;; Faces

(defface assistant-inbox-unread
  '((((background dark)) :foreground "#7cc7ff" :weight bold)
    (t :foreground "#0b62c4" :weight bold))
  "Face for the unread dot in the inbox.")

(defface assistant-inbox-pill-wait-you
  '((((background dark)) :background "#7a4a00" :foreground "#ffe2a8" :weight bold)
    (t :background "#ffe2a8" :foreground "#6b3d00" :weight bold))
  "Face for the WAIT YOU status pill.")

(defface assistant-inbox-pill-active
  '((((background dark)) :background "#1f4f3a" :foreground "#b8f0d0")
    (t :background "#d3f2e1" :foreground "#14532d"))
  "Face for the ACTIVE status pill.")

(defface assistant-inbox-pill-draft
  '((((background dark)) :background "#4a2f6b" :foreground "#e6d4ff")
    (t :background "#eadcff" :foreground "#4c1d95"))
  "Face for the DRAFT status pill.")

(defface assistant-inbox-pill-done
  '((((background dark)) :background "#3a3a3a" :foreground "#bdbdbd")
    (t :background "#e6e6e6" :foreground "#555555"))
  "Face for the DONE status pill.")

(defface assistant-inbox-title
  '((t :weight bold))
  "Face for unread thread titles.")

(defface assistant-inbox-read-title
  '((t :inherit default))
  "Face for read thread titles.")

(defface assistant-inbox-banner
  '((((background dark)) :background "#232a36" :extend t)
    (t :background "#eef2f7" :extend t))
  "Face for the thread banner.")

(defface assistant-inbox-turn-header
  '((((background dark)) :background "#2b2b2b" :extend t :weight bold)
    (t :background "#f3f3f3" :extend t :weight bold))
  "Base face for a per-turn author header.")

(defface assistant-inbox-author-1
  '((((background dark)) :foreground "#8ecbff")
    (t :foreground "#0b5394"))
  "Author colour, first of four.")

(defface assistant-inbox-author-2
  '((((background dark)) :foreground "#f2a6c8")
    (t :foreground "#a0135a"))
  "Author colour, second of four.")

(defface assistant-inbox-author-3
  '((((background dark)) :foreground "#9fe0a8")
    (t :foreground "#1d6b2f"))
  "Author colour, third of four.")

(defface assistant-inbox-author-4
  '((((background dark)) :foreground "#f0c674")
    (t :foreground "#8a5a00"))
  "Author colour, fourth of four.")

(defface assistant-inbox-new-badge
  '((((background dark)) :background "#7a4a00" :foreground "#ffe2a8" :weight bold)
    (t :background "#ffe2a8" :foreground "#6b3d00" :weight bold))
  "Face for the NEW badge on turns newer than the last read.")

(defface assistant-inbox-meta
  '((t :inherit shadow))
  "Face for secondary information such as timestamps.")

;;; Small helpers

(defun assistant-inbox--user ()
  "Return the name used for turns posted by this user."
  (or assistant-inbox-user (capitalize (user-login-name))))

(defun assistant-inbox--author-id (author)
  "Derive a filename-safe ID from the display name AUTHOR."
  (unless (and (stringp author)
               (not (string-empty-p (string-trim author)))
               (not (string-match-p "[\n\r]" author)))
    (user-error "Author must be a nonempty single-line name"))
  (let ((id (downcase (replace-regexp-in-string
                       "[^[:alnum:]_-]+" "-" (string-trim author)))))
    (unless (string-match-p "[[:alnum:]]" id)
      (user-error "Author must contain a letter or digit: %s" author))
    id))

(defun assistant-inbox--root (&optional dir)
  "Return the expanded inbox root, DIR or `assistant-inbox-directory'."
  (file-name-as-directory (expand-file-name (or dir assistant-inbox-directory))))

(defun assistant-inbox--read-file (file)
  "Return the contents of FILE as a string, or nil if it cannot be read."
  (when (file-readable-p file)
    (with-temp-buffer
      (insert-file-contents file)
      (buffer-string))))

(defconst assistant-inbox--metadata-keys
  '("STATE" "WAITING_ON" "TITLE" "AUTHOR")
  "The supported leading turn metadata keys.")

(defun assistant-inbox--header (text)
  "Return (METADATA . BODY) from the leading metadata block of TEXT.
A blank line after the header separates the body, even when the body starts
with a keyword.  Ordinary Org keywords are part of the body."
  (let ((lines (split-string (or text "") "\n"))
        metadata)
    (while (and lines
                (string-match "\\`#\\+\\([A-Za-z_]+\\):[ \t]*\\(.*\\)\\'" (car lines))
                (member (upcase (match-string 1 (car lines)))
                        assistant-inbox--metadata-keys))
      (push (cons (upcase (match-string 1 (car lines)))
                  (string-trim (match-string 2 (car lines))))
            metadata)
      (pop lines))
    (when (and metadata lines (string-empty-p (string-trim (car lines))))
      (pop lines))
    (cons (nreverse metadata) (string-join lines "\n"))))

(defun assistant-inbox--keywords (text)
  "Return the leading metadata alist from TEXT."
  (car (assistant-inbox--header text)))

(defun assistant-inbox--strip-keywords (text)
  "Return TEXT without its leading metadata block."
  (cdr (assistant-inbox--header text)))

(defun assistant-inbox--normalize-state (value)
  "Return VALUE as one of the symbols wait-you, active, done, or nil."
  (when (and value (not (string-empty-p value)))
    (pcase (upcase (replace-regexp-in-string "[_ ]" "-" (string-trim value)))
      ((or "WAIT-YOU" "WAITING" "WAITING-ON-YOU") 'wait-you)
      ("DONE" 'done)
      (_ 'active))))

(defun assistant-inbox--format-stamp (stamp)
  "Turn a YYYYMMDD-HHMMSS STAMP into \"YYYY-MM-DD HH:MM\"."
  (if (and stamp
           (string-match
            "\\`\\([0-9]\\{4\\}\\)\\([0-9]\\{2\\}\\)\\([0-9]\\{2\\}\\)-\\([0-9]\\{2\\}\\)\\([0-9]\\{2\\}\\)"
            stamp))
      (format "%s-%s-%s %s:%s"
              (match-string 1 stamp) (match-string 2 stamp) (match-string 3 stamp)
              (match-string 4 stamp) (match-string 5 stamp))
    (or stamp "")))

(defun assistant-inbox--stamp-time (stamp)
  "Return local time represented by STAMP, or nil if it is invalid."
  (when (and stamp (string-match-p "\\`[0-9]\\{8\\}-[0-9]\\{6\\}\\'" stamp))
    (condition-case nil
        (let ((time (encode-time
                     (string-to-number (substring stamp 13 15))
                     (string-to-number (substring stamp 11 13))
                     (string-to-number (substring stamp 9 11))
                     (string-to-number (substring stamp 6 8))
                     (string-to-number (substring stamp 4 6))
                     (string-to-number (substring stamp 0 4)))))
          (when (equal stamp (format-time-string "%Y%m%d-%H%M%S" time))
            time))
      (error nil))))

(defun assistant-inbox--relative-stamp (stamp &optional now)
  "Display STAMP relative to NOW (default current time)."
  (let* ((time (assistant-inbox--stamp-time stamp))
         (now (or now (current-time)))
         (seconds (and time (float-time (time-subtract now time)))))
    (cond
     ((null time) (or stamp ""))
     ((and (>= seconds 0) (< seconds 60)) "just now")
     ((and (>= seconds 60) (< seconds 3600))
      (let ((minutes (floor (/ seconds 60))))
        (format "%d %s ago" minutes (if (= minutes 1) "min" "mins"))))
     ((equal (format-time-string "%Y%m%d" time)
             (format-time-string "%Y%m%d" now))
      (format-time-string "%H:%M" time))
     (t (format-time-string "%Y-%m-%d" time)))))

(defun assistant-inbox--author-face (author)
  "Return a stable author colour face for AUTHOR."
  (or (cdr (assoc-string (or author "") assistant-inbox-author-faces t))
      (nth (mod (abs (sxhash-equal (downcase (or author "")))) 4)
           '(assistant-inbox-author-1 assistant-inbox-author-2
             assistant-inbox-author-3 assistant-inbox-author-4))))

(defun assistant-inbox--slug (title)
  "Return a file-name slug for TITLE."
  (let ((slug (downcase (string-trim title))))
    (setq slug (replace-regexp-in-string "[^a-z0-9]+" "-" slug))
    (setq slug (replace-regexp-in-string "\\`-+\\|-+\\'" "" slug))
    (if (string-empty-p slug) "thread" slug)))

(defconst assistant-inbox--uuid-regexp
  "\\`[0-9a-f]\\{8\\}-[0-9a-f]\\{4\\}-4[0-9a-f]\\{3\\}-[89ab][0-9a-f]\\{3\\}-[0-9a-f]\\{12\\}\\'"
  "Canonical UUIDv4 thread directory name.")

(defun assistant-inbox--canonical-dir (dir)
  "Return the canonical absolute directory for DIR."
  (file-name-as-directory (file-truename (expand-file-name dir))))

(defun assistant-inbox--title (dir id opening messages)
  "Choose a display title for DIR with ID, OPENING and MESSAGES."
  (let* ((title (string-trim
                 (or (assistant-inbox--read-file (expand-file-name "title" dir)) "")))
         (body (or (plist-get opening :body) (plist-get (car messages) :body)))
         (words (split-string (or body "") "[ \t\n\r]+" t)))
    (cond
     ((not (string-empty-p title)) title)
     ((plist-get opening :title))
     (words (concat (string-join (seq-take words 30) " ")
                    (if (> (length words) 30) "…" "")))
     ((string-match-p assistant-inbox--uuid-regexp id) "Untitled")
     (t (replace-regexp-in-string "\\`[0-9]\\{8\\}-" "" id)))))

;;; Turns and threads

(defvar-local assistant-inbox--reply-thread nil
  "Thread directory a reply composer writes into.")

(defun assistant-inbox--turn-files (thread-dir)
  "Return the turn file names in THREAD-DIR, sorted chronologically."
  (sort (seq-filter (lambda (name)
                      (let ((path (expand-file-name name thread-dir)))
                        (and (string-match-p assistant-inbox--turn-regexp name)
                             (file-regular-p path)
                             (not (file-symlink-p path)))))
                    (directory-files thread-dir nil nil t))
        #'string<))

(defun assistant-inbox--parse-turn (thread-dir name)
  "Return a plist describing turn NAME in THREAD-DIR, or nil."
  (when (string-match assistant-inbox--turn-regexp name)
    ;; Reading the file runs other matches, so capture the groups first.
    (let* ((stamp (match-string 1 name))
           (author (match-string 2 name))
           (status-turn (and (match-string 3 name) t))
           (markdown (equal (match-string 4 name) "md"))
           (text (or (assistant-inbox--read-file (expand-file-name name thread-dir)) ""))
           (kw (assistant-inbox--keywords text)))
      (list :file name
            :stamp stamp
            :author (or (cdr (assoc "AUTHOR" kw)) (capitalize author))
            :status-turn status-turn
            :markdown markdown
            :state (assistant-inbox--normalize-state (cdr (assoc "STATE" kw)))
            :waiting-on (cdr (assoc "WAITING_ON" kw))
            :body (assistant-inbox--strip-keywords text)))))

(defun assistant-inbox--opening (thread-dir)
  "Return a plist for the opening file of THREAD-DIR, or nil."
  (let ((file (seq-find (lambda (f) (file-readable-p (expand-file-name f thread-dir)))
                        '("opening.org" "opening.md"))))
    (when file
      (let* ((text (or (assistant-inbox--read-file (expand-file-name file thread-dir)) ""))
             (kw (assistant-inbox--keywords text)))
        (list :file file
              :markdown (string-suffix-p ".md" file)
              :title (or (cdr (assoc "TITLE" kw))
                         ;; A Markdown opening usually has no #+TITLE, so use
                         ;; its first "# Heading" instead.
                         (and (string-match "^#[ 	]+\\(.+\\)$" text)
                              (string-trim (match-string 1 text))))
              :author (cdr (assoc "AUTHOR" kw))
              :state (assistant-inbox--normalize-state (cdr (assoc "STATE" kw)))
              :waiting-on (cdr (assoc "WAITING_ON" kw))
              :body (assistant-inbox--strip-keywords text))))))

(defun assistant-inbox--draft-p (thread-dir)
  "Return non-nil if an unsent draft exists for THREAD-DIR.
A draft is a live composer buffer with text, or a file named
.draft.AUTHOR.org in the thread directory."
  (let ((thread-dir (assistant-inbox--canonical-dir thread-dir)))
    (or (seq-some (lambda (buf)
                    (with-current-buffer buf
                      (and (derived-mode-p 'assistant-inbox-reply-mode)
                           (equal assistant-inbox--reply-thread thread-dir)
                           (not (string-empty-p
                                 (string-trim (buffer-string)))))))
                  (buffer-list))
        (seq-some (lambda (f) (string-match-p "\\`\\.draft\\." f))
                  (directory-files thread-dir nil nil t)))))

(defun assistant-inbox--infer-state (turn)
  "Guess the state implied by TURN, a message that sets no #+STATE.
A #+WAITING_ON naming this user means wait-you, any other #+WAITING_ON
means active, and otherwise a message from someone else means wait-you
while a message from this user means active."
  (let ((w (plist-get turn :waiting-on)))
    (cond ((and w (not (string-empty-p w)))
           (if (string-equal-ignore-case w (assistant-inbox--user)) 'wait-you 'active))
          ((string-equal-ignore-case (plist-get turn :author) (assistant-inbox--user)) 'active)
          (t 'wait-you))))

(defun assistant-inbox-read-thread (thread-dir)
  "Return a plist describing the thread in THREAD-DIR."
  (let* ((thread-dir (assistant-inbox--canonical-dir thread-dir))
         (id (file-name-nondirectory (directory-file-name thread-dir)))
         (opening (assistant-inbox--opening thread-dir))
         (turns (delq nil (mapcar (lambda (n) (assistant-inbox--parse-turn thread-dir n))
                                  (assistant-inbox--turn-files thread-dir))))
         (messages (seq-remove (lambda (turn) (plist-get turn :status-turn)) turns))
         (newest-first (nreverse (copy-sequence turns)))
         (explicit (seq-find (lambda (turn) (plist-get turn :state)) newest-first))
         (newer (and explicit
                     (car (last (seq-filter (lambda (turn)
                                 (and (not (plist-get turn :status-turn))
                                      (string< (plist-get explicit :file)
                                               (plist-get turn :file))))
                               messages)))))
         (newest-message (car (last messages)))
         (state (cond (newer (assistant-inbox--infer-state newer))
                      (explicit (plist-get explicit :state))
                      (newest-message (assistant-inbox--infer-state newest-message))
                      ((plist-get opening :state))
                      (t 'active)))
         (explicit-waiting (seq-find (lambda (turn)
                                       (let ((w (plist-get turn :waiting-on)))
                                         (and w (not (string-empty-p w)))))
                                     newest-first))
         (waiting
          (cond
           ;; A message written after the last explicit #+WAITING_ON replaces
           ;; it: the writer names who is next, or it is whoever did not write.
           ((and newest-message
                 (or (null explicit-waiting)
                     (string< (plist-get explicit-waiting :file)
                              (plist-get newest-message :file))))
            (let ((w (plist-get newest-message :waiting-on)))
              (cond ((and w (not (string-empty-p w))) w)
                    ((string-equal-ignore-case (plist-get newest-message :author)
                                               (assistant-inbox--user))
                     nil)
                    (t (assistant-inbox--user)))))
           (explicit-waiting (plist-get explicit-waiting :waiting-on))
           (t (let ((w (plist-get opening :waiting-on)))
                (and w (not (string-empty-p w)) w)))))
         (participants
          (delete-dups
           (delq nil
                 (append (list (plist-get opening :author))
                         (mapcar (lambda (turn)
                                   (unless (plist-get turn :status-turn)
                                     (plist-get turn :author)))
                                 turns)))))
         (latest (car (last messages)))
         (updated (if latest
                      (plist-get latest :stamp)
                    (format-time-string
                     "%Y%m%d-%H%M%S"
                     (file-attribute-modification-time (file-attributes thread-dir))))))
    (list :id id
          :dir thread-dir
          :title (assistant-inbox--title thread-dir id opening messages)
          :opening opening
          :turns turns
          :messages messages
          :state state
          :waiting-on waiting
          :participants participants
          :latest (plist-get latest :file)
          :updated updated
          :draft (assistant-inbox--draft-p thread-dir))))

(defun assistant-inbox-threads (&optional root)
  "Return plists for every thread under ROOT, newest update first."
  (let ((root (assistant-inbox--root root)))
    (if (not (file-directory-p root))
        (user-error "Inbox directory does not exist: %s" root)
      (sort (delq nil
                  (mapcar (lambda (name)
                            (let ((dir (expand-file-name name root)))
                              (when (and (file-directory-p dir)
                                         (not (file-symlink-p dir))
                                         (not (string-prefix-p "." name)))
                                (assistant-inbox-read-thread dir))))
                          (directory-files root nil nil t)))
            (lambda (a b)
              (string> (plist-get a :updated) (plist-get b :updated)))))))

;;; Local read state

(defun assistant-inbox--state-path (&optional root)
  "Return the read-state file for ROOT."
  (or assistant-inbox-state-file
      (expand-file-name ".assistant-inbox-state.eld" (assistant-inbox--root root))))

(defun assistant-inbox--load-state (&optional root)
  "Return the read-state alist for ROOT: thread id to last-read file."
  (let ((file (assistant-inbox--state-path root)))
    (when (file-readable-p file)
      (condition-case err
          (with-temp-buffer
            (insert-file-contents file)
            (goto-char (point-min))
            (let* ((read-circle nil)
                   (state (read (current-buffer))))
              (skip-chars-forward " \t\r\n")
              (unless (and (eobp)
                           (proper-list-p state)
                           (seq-every-p
                            (lambda (entry)
                              (and (consp entry)
                                   (stringp (car entry))
                                   (stringp (cdr entry))))
                            state))
                (error "Expected an alist of thread IDs and turn files"))
              state))
        (error
         (display-warning 'assistant-inbox
                          (format "Ignoring invalid read-state file %s: %s"
                                  file (error-message-string err)))
         nil)))))

(defun assistant-inbox--save-state (state &optional root)
  "Write STATE, an alist, to the read-state file for ROOT atomically."
  (let* ((file (expand-file-name (assistant-inbox--state-path root)))
         (_ (make-directory (file-name-directory file) t))
         (tmp (make-temp-file (expand-file-name ".assistant-inbox-state-"
                                               (file-name-directory file)))))
    (with-temp-file tmp
      (let ((print-length nil)
            (print-level nil))
        (prin1 state (current-buffer)))
      (insert "\n"))
    (rename-file tmp file t)))

(defun assistant-inbox-thread-unread-p (thread &optional root)
  "Return non-nil if THREAD has messages newer than its last-read marker."
  (let* ((seen (cdr (assoc (plist-get thread :id) (assistant-inbox--load-state root))))
         (latest (plist-get thread :latest)))
    (and latest (or (null seen) (string< seen latest)))))

(defun assistant-inbox--set-last-read (thread file &optional root)
  "Record FILE as the last-read message of THREAD."
  (let* ((state (assistant-inbox--load-state root))
         (id (plist-get thread :id)))
    (unless (equal file (cdr (assoc id state)))
      (setq state (assoc-delete-all id state))
      (when file (push (cons id file) state))
      (assistant-inbox--save-state state root))))

(defun assistant-inbox-mark-read (thread &optional root)
  "Mark THREAD read up to its newest message."
  (assistant-inbox--set-last-read thread (plist-get thread :latest) root))

(defun assistant-inbox-mark-unread (thread &optional root)
  "Mark THREAD unread by forgetting its last-read marker."
  (assistant-inbox--set-last-read thread nil root))

;;; Filtering and pills

(defun assistant-inbox-waiting-on-you-p (thread)
  "Return non-nil if THREAD is waiting on this user."
  (and (not (eq (plist-get thread :state) 'done))
       (or (eq (plist-get thread :state) 'wait-you)
           (let ((w (plist-get thread :waiting-on)))
             (and w (string-equal-ignore-case w (assistant-inbox--user)))))))

(defun assistant-inbox-filter-threads (threads filter &optional root)
  "Return the THREADS kept by FILTER, one of `assistant-inbox--filters'."
  (pcase filter
    ('waiting (seq-filter #'assistant-inbox-waiting-on-you-p threads))
    ('unread (seq-filter (lambda (th) (assistant-inbox-thread-unread-p th root)) threads))
    ('done (seq-filter (lambda (th) (eq (plist-get th :state) 'done)) threads))
    (_ threads)))

(defun assistant-inbox--pill (thread)
  "Return a fixed-width status pill string for THREAD."
  (pcase-let ((`(,label ,face)
               (pcase (if (plist-get thread :draft) 'draft (plist-get thread :state))
                 ('draft '("DRAFT" assistant-inbox-pill-draft))
                 ('wait-you '("WAIT YOU" assistant-inbox-pill-wait-you))
                 ('done '("DONE" assistant-inbox-pill-done))
                 (_ '("ACTIVE" assistant-inbox-pill-active)))))
    (propertize (format " %-8s " label) 'face face)))

;;; Writing turns

(defun assistant-inbox--unused-turn-name (thread-dir author &optional status)
  "Return a turn file name in THREAD-DIR for AUTHOR that does not exist yet.
When STATUS is non-nil, the name marks a status turn.
The name also sorts after every existing turn file, so a turn written in
the same second as an earlier one, or by an author whose name sorts
earlier, still counts as the newest turn."
  (let* ((time (current-time))
         (last-name (car (last (assistant-inbox--turn-files thread-dir))))
         (last-time (and last-name
                         (assistant-inbox--stamp-time (substring last-name 0 15))))
         name)
    (when last-name
      (unless last-time
        (user-error "Invalid timestamp in %s; lint the discussion first" last-name))
      (when (time-less-p time last-time)
        (setq time last-time)))
    (while (null name)
      (let ((candidate (format "%s.%s%s.org"
                               (format-time-string "%Y%m%d-%H%M%S" time)
                               (downcase author)
                               (if status ".status" ""))))
        (if (or (file-exists-p (expand-file-name candidate thread-dir))
                (and last-name (not (string< last-name candidate))))
            (setq time (time-add time 1))
          (setq name candidate))))
    name))

(defun assistant-inbox-write-turn (thread-dir text &optional author status)
  "Write TEXT as a new turn by AUTHOR in THREAD-DIR and return its path.
The file is written to a temporary file and hard-linked into place, and
an existing file is never overwritten.  When STATUS is non-nil, write a
status turn instead of a message."
  (let* ((author (or author (assistant-inbox--user)))
         (author-id (assistant-inbox--author-id author))
         (metadata (assistant-inbox--keywords text))
         (thread-dir (assistant-inbox--canonical-dir thread-dir))
         (tmp (make-temp-file (expand-file-name ".assistant-inbox-turn-" thread-dir)))
         target)
    ;; Preserve the display name if the filename cannot represent it.
    (when (and (not (assoc "AUTHOR" metadata))
               (not (string-equal-ignore-case author author-id)))
      (setq text (concat "#+AUTHOR: " author "\n"
                         (unless metadata "\n") text)))
    (with-temp-file tmp
      (insert text)
      (unless (string-suffix-p "\n" text) (insert "\n")))
    (unwind-protect
        (progn
          (while (null target)
            (let ((candidate (expand-file-name
                              (assistant-inbox--unused-turn-name thread-dir author-id status)
                              thread-dir)))
              ;; `add-name-to-file' fails if the target exists, so a racing
              ;; writer cannot be overwritten.
              (condition-case nil
                  (progn (add-name-to-file tmp candidate) (setq target candidate))
                (file-already-exists nil))))
          target)
      (when (file-exists-p tmp) (delete-file tmp)))))

;;; Inbox view

(defvar-local assistant-inbox--root nil
  "Inbox root shown by this buffer.")

(defvar-local assistant-inbox--observed-turns nil
  "Hash table of message file identities observed by this inbox buffer.
Nil means the initial scan has not yet established a baseline.")

(defvar-local assistant-inbox--filter 'all
  "Current inbox filter.")

(defvar-local assistant-inbox--thread-dir nil
  "Thread directory shown or replied to by this buffer.")

(defvar-local assistant-inbox--thread-root nil
  "Inbox root of the thread shown by this buffer.")

(defvar-local assistant-inbox--seen-before nil
  "Last-read marker before this thread was opened, for NEW badges.")

(autoload 'assistant-inbox-lint "assistant-inbox-lint"
  "Check the discussion file format." t)

(defvar assistant-inbox-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "n") #'next-line)
    (define-key map (kbd "p") #'previous-line)
    (define-key map (kbd "RET") #'assistant-inbox-open-thread)
    ;; Wait for button release instead of starting a text selection.
    (define-key map [down-mouse-1] #'ignore)
    (define-key map [double-down-mouse-1] #'ignore)
    (define-key map [mouse-1] #'assistant-inbox-mouse-select-row)
    (define-key map [double-mouse-1] #'assistant-inbox-mouse-open-thread)
    (define-key map (kbd "r") #'assistant-inbox-reply)
    (define-key map (kbd "f") #'assistant-inbox-cycle-filter)
    (define-key map (kbd "a") #'assistant-inbox-toggle-done)
    (define-key map (kbd "m") #'assistant-inbox-toggle-read)
    (define-key map (kbd "N") #'assistant-inbox-new-thread)
    (define-key map (kbd "t") #'assistant-inbox-set-title)
    (define-key map (kbd "L") #'assistant-inbox-lint)
    (define-key map (kbd "g") #'assistant-inbox-refresh)
    map)
  "Keymap for `assistant-inbox-mode'.")

(define-derived-mode assistant-inbox-mode tabulated-list-mode "Assistant-Inbox"
  "Major mode for the assistant inbox.

\\{assistant-inbox-mode-map}"
  (setq tabulated-list-format
        (vector '("" 2 nil)
                '("Status" 10 nil)
                '("Thread" 40 t)
                '("Participants" 24 t)
                '("Turns" 5 t :right-align t)
                '("Updated" 16 assistant-inbox--updated-less-p)))
  (setq tabulated-list-padding 1)
  (tabulated-list-init-header)
  (setq-local revert-buffer-function (lambda (&rest _) (assistant-inbox-refresh))))

(defun assistant-inbox--thread-at-point ()
  "Return the thread plist on the current inbox line, or signal an error."
  (unless (derived-mode-p 'assistant-inbox-mode)
    (user-error "Not in an assistant inbox buffer"))
  (or (tabulated-list-get-id)
      (user-error "No thread on this line")))

(defun assistant-inbox--updated-less-p (a b)
  "Compare inbox rows A and B by their actual timestamp."
  (string< (plist-get (car a) :updated) (plist-get (car b) :updated)))

(defun assistant-inbox--entry (thread root)
  "Return a tabulated-list entry for THREAD in ROOT."
  (let ((unread (assistant-inbox-thread-unread-p thread root)))
    (list thread
          (vector (if unread (propertize "●" 'face 'assistant-inbox-unread) " ")
                  (assistant-inbox--pill thread)
                  (propertize (plist-get thread :title)
                              'face (if unread 'assistant-inbox-title
                                      'assistant-inbox-read-title))
                  (string-join (plist-get thread :participants) ", ")
                  (number-to-string (length (plist-get thread :messages)))
                  (assistant-inbox--relative-stamp (plist-get thread :updated))))))

(defun assistant-inbox--filter-label (filter)
  "Return the display label of FILTER."
  (pcase filter
    ('waiting "Waiting on you")
    ('unread "Unread")
    ('done "Done")
    (_ "All")))

(defun assistant-inbox--update-header (threads shown root)
  "Set the header line from THREADS, the SHOWN subset, and ROOT."
  (let ((unread (seq-count (lambda (th) (assistant-inbox-thread-unread-p th root)) threads))
        (waiting (seq-count #'assistant-inbox-waiting-on-you-p threads)))
    (setq header-line-format
          (concat
           (propertize (format " %d unread · %d waiting on you · filter: %s (%d/%d) "
                               unread waiting
                               (assistant-inbox--filter-label assistant-inbox--filter)
                               (length shown) (length threads))
                       'face 'assistant-inbox-banner)
           (propertize
            "  [n/p] move  [RET] open  [r] reply  [f] filter  [a] done  [m] read  [N] new  [t] title  [L] lint  [g] refresh"
            'face 'assistant-inbox-meta)))))

(defun assistant-inbox--notify-new-turns (threads root)
  "Observe messages in THREADS and notify for new unread turns under ROOT."
  (let ((initial (null assistant-inbox--observed-turns))
        (state (assistant-inbox--load-state root))
        new-turns)
    (when initial
      (setq assistant-inbox--observed-turns (make-hash-table :test #'equal)))
    (dolist (thread threads)
      (let* ((id (plist-get thread :id))
             (seen (cdr (assoc id state))))
        (dolist (turn (plist-get thread :messages))
          (let* ((file (plist-get turn :file))
                 (identity (cons id file)))
            (unless (gethash identity assistant-inbox--observed-turns)
              (puthash identity t assistant-inbox--observed-turns)
              (when (and (not initial)
                         (or (null seen) (string< seen file))
                         (not (string-equal-ignore-case
                               (plist-get turn :author) (assistant-inbox--user))))
                (push (cons thread turn) new-turns)))))))
    ;; Record the entire scan before invoking user code, which may refresh again.
    (dolist (entry (nreverse new-turns))
      (run-hook-with-args 'assistant-inbox-new-turn-hook (car entry) (cdr entry)))))

(defun assistant-inbox--render-inbox (threads root)
  "Render THREADS for ROOT, keeping point on the same thread."
  (let ((shown (assistant-inbox-filter-threads threads assistant-inbox--filter root))
        (current (tabulated-list-get-id)))
    (setq tabulated-list-entries (mapcar (lambda (th) (assistant-inbox--entry th root)) shown))
    (tabulated-list-print t)
    (assistant-inbox--update-header threads shown root)
    (when current
      (let ((id (plist-get current :id)))
        (goto-char (point-min))
        (while (and (not (eobp))
                    (not (equal id (plist-get (tabulated-list-get-id) :id))))
          (forward-line 1))))))

(defun assistant-inbox-refresh ()
  "Refresh the inbox buffer, keeping point on the same thread."
  (interactive)
  (let* ((root (or assistant-inbox--root (assistant-inbox--root)))
         (threads (assistant-inbox-threads root)))
    (assistant-inbox--render-inbox threads root)
    (assistant-inbox--notify-new-turns threads root)))

(defun assistant-inbox-cycle-filter ()
  "Cycle the inbox filter: All, Waiting on you, Unread, Done."
  (interactive)
  (let ((rest (cdr (memq assistant-inbox--filter assistant-inbox--filters))))
    (setq assistant-inbox--filter (or (car rest) 'all)))
  (assistant-inbox-refresh)
  (goto-char (point-min)))

(defun assistant-inbox-open-thread ()
  "Open the thread at point in another window and mark it read."
  (interactive)
  (let ((thread (assistant-inbox--thread-at-point))
        (root assistant-inbox--root)
        (inbox (current-buffer)))
    (assistant-inbox-show-thread (plist-get thread :dir) root)
    (when (buffer-live-p inbox)
      (with-current-buffer inbox (assistant-inbox-refresh)))))

(defun assistant-inbox-mouse-select-row (event)
  "Select the inbox row clicked in EVENT, returning non-nil if it has a thread."
  (interactive "e")
  (let* ((posn (event-end event))
         (window (posn-window posn))
         (position (posn-point posn)))
    (when (and (window-live-p window)
               (integer-or-marker-p position)
               (with-current-buffer (window-buffer window)
                 (and (derived-mode-p 'assistant-inbox-mode)
                      (tabulated-list-get-id position))))
      (mouse-set-point event)
      (beginning-of-line)
      (deactivate-mark)
      t)))

(defun assistant-inbox-mouse-open-thread (event)
  "Open the inbox row double-clicked in EVENT, if any."
  (interactive "e")
  (when (assistant-inbox-mouse-select-row event)
    (assistant-inbox-open-thread)))

(defun assistant-inbox-reply ()
  "Open a reply composer for the thread at point or the current thread."
  (interactive)
  (let ((dir (cond ((derived-mode-p 'assistant-inbox-mode)
                    (plist-get (assistant-inbox--thread-at-point) :dir))
                   (assistant-inbox--thread-dir)
                   (t (user-error "No thread here")))))
    (assistant-inbox-compose-reply dir)))

(defun assistant-inbox-toggle-read ()
  "Toggle read/unread for the thread at point."
  (interactive)
  (let ((thread (assistant-inbox--thread-at-point)))
    (if (assistant-inbox-thread-unread-p thread assistant-inbox--root)
        (assistant-inbox-mark-read thread assistant-inbox--root)
      (assistant-inbox-mark-unread thread assistant-inbox--root))
    (assistant-inbox-refresh)))

(defun assistant-inbox-toggle-done ()
  "Mark the thread at point done, or reopen it if it is already done.
This appends a small status turn, so no existing file is changed."
  (interactive)
  (let* ((thread (assistant-inbox--thread-at-point))
         (done (eq (plist-get thread :state) 'done)))
    (assistant-inbox-write-turn
     (plist-get thread :dir)
     (format "#+STATE: %s\n#+AUTHOR: %s\n" (if done "ACTIVE" "DONE") (assistant-inbox--user))
     nil t)
    (assistant-inbox-refresh)
    (message (if done "Thread reopened" "Thread marked done"))))

(defun assistant-inbox-new-thread ()
  "Create a UUID thread and open a blank composer without asking for a title."
  (interactive)
  (let* ((root (or assistant-inbox--root assistant-inbox--thread-root
                   (assistant-inbox--root)))
         (id (downcase (org-id-uuid)))
         (dir (file-name-as-directory (expand-file-name id root))))
    (make-directory root t)
    (make-directory dir)
    (assistant-inbox-compose-reply dir t)
    dir))

(defun assistant-inbox--add-alias (dir title)
  "Create a readable symlink to UUID thread DIR based on TITLE.
Preserve any existing aliases and never overwrite another path."
  (let* ((id (file-name-nondirectory (directory-file-name dir)))
         (root (file-name-directory (directory-file-name dir)))
         (base (assistant-inbox--slug title))
         (alias (expand-file-name base root))
         (n 2))
    (while (and (or (file-exists-p alias) (file-symlink-p alias))
                (not (and (file-symlink-p alias)
                          (equal (ignore-errors (assistant-inbox--canonical-dir alias))
                                 (assistant-inbox--canonical-dir dir)))))
      (setq alias (expand-file-name (format "%s-%d" base n) root)
            n (1+ n)))
    (unless (file-symlink-p alias)
      (make-symbolic-link id alias))
    alias))

(defun assistant-inbox-set-title (title)
  "Set TITLE for the current thread, and add a readable alias to a UUID thread.
The UUID stays the identity; old aliases remain valid."
  (interactive
   (list (read-string "Thread title: ")))
  (let* ((dir (cond ((derived-mode-p 'assistant-inbox-mode)
                     (plist-get (assistant-inbox--thread-at-point) :dir))
                    (assistant-inbox--thread-dir)
                    (t (user-error "No thread here"))))
         (title (string-trim title))
         (id (file-name-nondirectory (directory-file-name dir)))
         (root (file-name-directory (directory-file-name dir))))
    (when (or (string-empty-p title) (string-match-p "[\n\r]" title))
      (user-error "Title must be a nonempty single line"))
    (let ((path (expand-file-name "title" dir)))
      (when (file-symlink-p path)
        (user-error "Title is a symlink; not modifying it"))
      (with-temp-file path
        (insert title "\n")))
    (when (string-match-p assistant-inbox--uuid-regexp id)
      (assistant-inbox--add-alias dir title))
    (assistant-inbox--refresh-related dir root)))

;;; Thread viewer

(defvar assistant-inbox-thread-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "r") #'assistant-inbox-reply)
    (define-key map (kbd "g") #'assistant-inbox-refresh-thread)
    (define-key map (kbd "q") #'quit-window)
    (define-key map (kbd "n") #'assistant-inbox-next-turn)
    (define-key map (kbd "p") #'assistant-inbox-previous-turn)
    (define-key map (kbd "i") #'assistant-inbox-toggle-images)
    (define-key map (kbd "t") #'assistant-inbox-set-title)
    map)
  "Keymap for `assistant-inbox-thread-mode', active while read-only.")

(define-derived-mode assistant-inbox-thread-mode org-mode "Assistant-Thread"
  "Read-only joined view of one assistant thread.
TAB folds and unfolds headings as in `org-mode'.

\\{assistant-inbox-thread-mode-map}"
  :after-hook (display-line-numbers-mode -1)
  (setq buffer-read-only t)
  (visual-line-mode 1)
  (setq-local header-line-format '(:eval (assistant-inbox--sticky-author)))
  (dolist (pkg '(org-modern olivetti mixed-pitch))
    (require pkg nil t))
  (dolist (fn '(org-modern-mode olivetti-mode mixed-pitch-mode))
    (when (fboundp fn)
      (ignore-errors (funcall fn 1)))))

(defun assistant-inbox--install-thread-map ()
  "Install the thread keymap over `org-mode-map' while read-only."
  (use-local-map (if buffer-read-only
                     (make-composed-keymap assistant-inbox-thread-mode-map org-mode-map)
                   org-mode-map)))

(defun assistant-inbox--thread-buffer-name (thread-dir)
  "Return the viewer buffer name for THREAD-DIR."
  (format "*Assistant Thread: %s*"
          (file-name-nondirectory (directory-file-name thread-dir))))

(defun assistant-inbox--insert-banner (thread)
  "Insert the thread banner for THREAD."
  (let ((start (point)))
    (insert (propertize (plist-get thread :title) 'face '(:weight bold :height 1.2))
            "   " (assistant-inbox--pill thread))
    (when (plist-get thread :waiting-on)
      (insert (propertize (format "   waiting on %s" (plist-get thread :waiting-on))
                          'face 'assistant-inbox-meta)))
    (insert "\n"
            (propertize (format "%s · %d turns · updated %s"
                                (string-join (plist-get thread :participants) ", ")
                                (length (plist-get thread :messages))
                                (assistant-inbox--format-stamp (plist-get thread :updated)))
                        'face 'assistant-inbox-meta)
            "\n\n")
    (add-face-text-property start (point) 'assistant-inbox-banner 'append)))

(defun assistant-inbox--insert-turn-header (label author stamp new)
  "Insert a turn header with LABEL, AUTHOR, STAMP and a NEW badge if NEW."
  (let ((start (point)))
    (insert "* ")
    (let ((name-start (point)))
      (insert label)
      ;; Org fontifies heading text after rendering.  An overlay retains the
      ;; author colour independently of font-lock and Org Modern.
      (let ((colour (make-overlay name-start (point))))
        (overlay-put colour 'face (assistant-inbox--author-face author))
        (overlay-put colour 'priority 1)
        (overlay-put colour 'evaporate t)))
    (when stamp
      (insert (propertize (concat "  ·  " (assistant-inbox--format-stamp stamp))
                          'face 'assistant-inbox-meta)))
    (when new
      (insert "  " (propertize " NEW " 'face 'assistant-inbox-new-badge)))
    (insert "\n")
    (add-face-text-property start (point) 'assistant-inbox-turn-header 'append)
    (put-text-property start (point) 'assistant-inbox-turn t)))

(defun assistant-inbox--author-at (position)
  "Return the author of the turn containing POSITION, if any."
  (get-text-property (min position (max (point-min) (1- (point-max))))
                     'assistant-inbox-turn-author))

(defun assistant-inbox--sticky-author ()
  "Display the author of the turn at the top of the visible window."
  (if-let* ((window (if (eq (window-buffer (selected-window)) (current-buffer))
                       (selected-window)
                     (get-buffer-window (current-buffer) t)))
            (author (assistant-inbox--author-at (window-start window))))
      (propertize (concat "  " author)
                  'face (list '(:weight bold) (assistant-inbox--author-face author)))
    "  Discussion"))

(defun assistant-inbox--insert-turn-body (body markdown author start)
  "Insert BODY, wrapping MARKDOWN in an example block.
Tag the entire turn from START with AUTHOR."
  (insert (if markdown (assistant-inbox--quote-markdown body) body))
  (unless (bolp) (insert "\n"))
  (insert "\n")
  (put-text-property start (point) 'assistant-inbox-turn-author author))

(defun assistant-inbox--quote-markdown (body)
  "Return markdown BODY wrapped so Org shows it verbatim."
  (concat "#+BEGIN_EXAMPLE\n"
          (replace-regexp-in-string "^\\([ \t]*\\)#" "\\1,#" body)
          (if (string-suffix-p "\n" body) "" "\n")
          "#+END_EXAMPLE\n"))

(defun assistant-inbox-render-thread (thread seen-before)
  "Insert the joined view of THREAD into the current buffer.
Turns whose file name is after SEEN-BEFORE get a NEW badge.
Return the first unread turn position, or the newest turn position
if all turns are read.  Return point-min if there are no turns."
  (let ((inhibit-read-only t)
        first-unread newest)
    (erase-buffer)
    (assistant-inbox--insert-banner thread)
    (when-let* ((opening (plist-get thread :opening)))
      (let* ((start (point))
             (author (or (plist-get opening :author) "Opening")))
        (assistant-inbox--insert-turn-header
         (format "Opening%s" (if (plist-get opening :author)
                                  (concat " · " (plist-get opening :author))
                                ""))
         author nil nil)
        (assistant-inbox--insert-turn-body (plist-get opening :body)
                                           (plist-get opening :markdown)
                                           author start)))
    (dolist (turn (plist-get thread :messages))
      (let ((start (point))
            (author (plist-get turn :author))
            (new (or (null seen-before)
                     (string< seen-before (plist-get turn :file)))))
        (setq newest start)
        (when (and new (not first-unread))
          (setq first-unread start))
        (assistant-inbox--insert-turn-header
         author author (plist-get turn :stamp) new)
        (assistant-inbox--insert-turn-body (plist-get turn :body)
                                           (plist-get turn :markdown)
                                           author start)))
    (goto-char (point-min))
    (or first-unread newest (point-min))))

(defvar-local assistant-inbox--images-visible t
  "Whether previews are enabled in the thread viewer.")

(defun assistant-inbox--display-images ()
  "Display inline images in the current Org buffer when enabled."
  (when (and assistant-inbox--images-visible (display-graphic-p))
    (funcall (if (fboundp 'org-link-preview-region)
                 'org-link-preview-region
               'org-display-inline-images)
             t t)))

(defun assistant-inbox-show-thread (thread-dir &optional root)
  "Show THREAD-DIR as a joined read-only Org buffer and mark it read.
ROOT is the inbox root used for the read-state file.
Open at the first unread turn, or at the newest if all are read."
  (let* ((thread-dir (assistant-inbox--canonical-dir thread-dir))
         (root (or root (file-name-directory (directory-file-name thread-dir))))
         (thread (assistant-inbox-read-thread thread-dir))
         (seen (cdr (assoc (plist-get thread :id) (assistant-inbox--load-state root))))
         (buffer (get-buffer-create (assistant-inbox--thread-buffer-name thread-dir)))
         initial-position)
    (with-current-buffer buffer
      (assistant-inbox-thread-mode)
      (assistant-inbox--install-thread-map)
      (setq default-directory thread-dir
            assistant-inbox--thread-dir thread-dir
            assistant-inbox--thread-root root
            assistant-inbox--seen-before seen)
      (setq initial-position (assistant-inbox-render-thread thread seen))
      (setq buffer-read-only t)
      (assistant-inbox--display-images))
    (assistant-inbox-mark-read thread root)
    (pop-to-buffer buffer
                   (if (one-window-p)
                       '(display-buffer-pop-up-window (inhibit-same-window . t))
                     '(display-buffer-use-some-window)))
    (goto-char initial-position)
    (set-window-start (selected-window) initial-position)
    buffer))

(defun assistant-inbox-refresh-thread ()
  "Re-render the current thread buffer from disk."
  (interactive)
  (unless assistant-inbox--thread-dir
    (user-error "Not in a thread buffer"))
  (let ((thread (assistant-inbox-read-thread assistant-inbox--thread-dir))
        (pos (point)))
    (assistant-inbox-render-thread thread assistant-inbox--seen-before)
    (goto-char (min pos (point-max)))
    (assistant-inbox--display-images)
    (assistant-inbox-mark-read thread assistant-inbox--thread-root)))

(defun assistant-inbox--turn-positions ()
  "Return buffer positions of turn headers in the current thread buffer."
  (let (positions)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when (get-text-property (point) 'assistant-inbox-turn)
          (push (point) positions))
        (forward-line 1)))
    (nreverse positions)))

(defun assistant-inbox-next-turn ()
  "Move to the next turn header."
  (interactive)
  (let ((next (seq-find (lambda (p) (> p (line-beginning-position)))
                        (assistant-inbox--turn-positions))))
    (if next (goto-char next) (message "No next turn"))))

(defun assistant-inbox-previous-turn ()
  "Move to the previous turn header."
  (interactive)
  (let ((prev (car (last (seq-filter (lambda (p) (< p (line-beginning-position)))
                                    (assistant-inbox--turn-positions))))))
    (if prev (goto-char prev) (message "No previous turn"))))

(defun assistant-inbox-toggle-images ()
  "Toggle inline image display in the thread buffer."
  (interactive)
  (setq assistant-inbox--images-visible (not assistant-inbox--images-visible))
  (if assistant-inbox--images-visible
      (assistant-inbox--display-images)
    (funcall (if (fboundp 'org-link-preview-clear)
                 'org-link-preview-clear
               'org-remove-inline-images))))

;;; Reply composer

(defvar assistant-inbox-reply-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-c") #'assistant-inbox-post-reply)
    (define-key map (kbd "C-c C-k") #'assistant-inbox-discard-reply)
    (define-key map (kbd "C-c C-w") #'assistant-inbox-set-waiting-on)
    map)
  "Keymap for `assistant-inbox-reply-mode'.")

(defvar-local assistant-inbox--waiting-on nil
  "Recipient of the turn being composed.")

(defvar-local assistant-inbox--new-thread nil
  "Non-nil when the composer is starting a new thread.")

(defun assistant-inbox--composer-header ()
  "Refresh the composer header without modifying the message body."
  (setq header-line-format
        (propertize (format " C-c C-c post turn   C-c C-k discard   C-c C-w recipient: %s "
                            (or assistant-inbox--waiting-on "unspecified"))
                    'face 'assistant-inbox-banner)))

(define-derived-mode assistant-inbox-reply-mode org-mode "Assistant-Reply"
  "Compose a reply that is posted as a new turn file.

\\{assistant-inbox-reply-mode-map}"
  (assistant-inbox--composer-header))

(defun assistant-inbox-set-waiting-on (recipient)
  "Set RECIPIENT for the composed turn, outside the editable body."
  (interactive
   (list (read-string "Waiting on (empty for unspecified): "
                      assistant-inbox--waiting-on)))
  (setq recipient (string-trim recipient))
  (when (string-match-p "[\n\r]" recipient)
    (user-error "Recipient must be one line"))
  (setq assistant-inbox--waiting-on
        (unless (string-empty-p recipient) recipient))
  (assistant-inbox--composer-header))

(defun assistant-inbox-compose-reply (thread-dir &optional new)
  "Open a message composer for THREAD-DIR below the current window.
When NEW is non-nil, this is the opening turn of a new thread."
  (let* ((thread-dir (assistant-inbox--canonical-dir thread-dir))
         (root (or assistant-inbox--thread-root assistant-inbox--root
                   (file-name-directory (directory-file-name thread-dir))))
         (id (file-name-nondirectory (directory-file-name thread-dir)))
         (buffer (get-buffer-create (format "*Assistant Reply: %s*" id))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'assistant-inbox-reply-mode)
        (assistant-inbox-reply-mode)
        (setq default-directory thread-dir
              assistant-inbox--reply-thread thread-dir
              assistant-inbox--thread-root root
              assistant-inbox--new-thread new)
        (assistant-inbox-set-waiting-on assistant-inbox-reply-waiting-on)
        (set-buffer-modified-p nil)))
    (pop-to-buffer buffer '(display-buffer-below-selected (window-height . 12)))
    buffer))

(defun assistant-inbox--refresh-related (thread-dir root)
  "Refresh the inbox and the viewer for THREAD-DIR after a change."
  (let ((viewer (get-buffer (assistant-inbox--thread-buffer-name thread-dir))))
    (when (buffer-live-p viewer)
      (with-current-buffer viewer
        (when (derived-mode-p 'assistant-inbox-thread-mode)
          (assistant-inbox-refresh-thread)))))
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (and (derived-mode-p 'assistant-inbox-mode)
                 (equal assistant-inbox--root (assistant-inbox--root root)))
        (assistant-inbox-refresh)))))

(defun assistant-inbox-post-reply ()
  "Post the composer buffer as a new turn file."
  (interactive)
  (unless assistant-inbox--reply-thread
    (user-error "Not in a reply composer"))
  (let* ((thread-dir assistant-inbox--reply-thread)
         (root assistant-inbox--thread-root)
         (text (string-trim-right (buffer-string)))
         (new assistant-inbox--new-thread)
         (window (get-buffer-window (current-buffer))))
    (when (string-empty-p (string-trim text))
      (user-error "Reply is empty"))
    (let* ((metadata (concat (format "#+AUTHOR: %s\n" (assistant-inbox--user))
                             (if assistant-inbox--waiting-on
                                 (format "#+WAITING_ON: %s\n" assistant-inbox--waiting-on)
                               "")
                             "\n"))
           (file (assistant-inbox-write-turn thread-dir (concat metadata text))))
      (set-buffer-modified-p nil)
      (kill-buffer (current-buffer))
      (when (window-live-p window) (ignore-errors (delete-window window)))
      (assistant-inbox-mark-read (assistant-inbox-read-thread thread-dir) root)
      (assistant-inbox--refresh-related thread-dir root)
      (when new (assistant-inbox-show-thread thread-dir root))
      (message "Posted %s" (file-name-nondirectory file)))))

(defun assistant-inbox-discard-reply ()
  "Discard the reply draft and close the composer."
  (interactive)
  (let ((window (get-buffer-window (current-buffer)))
        (discard-dir (and assistant-inbox--new-thread assistant-inbox--reply-thread)))
    (set-buffer-modified-p nil)
    (kill-buffer (current-buffer))
    (when (window-live-p window) (ignore-errors (delete-window window)))
    ;; Non-recursive deletion preserves any file another participant has written.
    (when discard-dir (ignore-errors (delete-directory discard-dir)))
    (dolist (buf (buffer-list))
      (with-current-buffer buf
        (when (derived-mode-p 'assistant-inbox-mode)
          (assistant-inbox-refresh))))))

;;; Live refresh

(defvar assistant-inbox--watches nil
  "File notification descriptors held by the inbox.")

(defvar assistant-inbox--refresh-timer nil
  "Pending debounce timer for live refresh.")

(defun assistant-inbox--stop-watches ()
  "Remove all file notification watches."
  (dolist (w assistant-inbox--watches)
    (ignore-errors (file-notify-rm-watch w)))
  (setq assistant-inbox--watches nil))

(defun assistant-inbox--refresh-all ()
  "Refresh every live inbox and thread buffer."
  (setq assistant-inbox--refresh-timer nil)
  (let ((buffers (buffer-list))
        inboxes)
    ;; Observe new unread turns before visible readers mark them read.
    (dolist (buf buffers)
      (when (buffer-live-p buf)
        (with-current-buffer buf
          (when (derived-mode-p 'assistant-inbox-mode)
            (ignore-errors
              (let* ((root (or assistant-inbox--root (assistant-inbox--root)))
                     (threads (assistant-inbox-threads root)))
                (push (list buf root threads) inboxes)
                (assistant-inbox--notify-new-turns threads root)))))))
    (dolist (buf buffers)
      (when (buffer-live-p buf)
        (with-current-buffer buf
          (when (and (derived-mode-p 'assistant-inbox-thread-mode)
                     assistant-inbox--thread-dir
                     (get-buffer-window buf t))
            (ignore-errors (assistant-inbox-refresh-thread))))))
    ;; Reuse the scan but render with the readers' updated read markers.
    (pcase-dolist (`(,buf ,root ,threads) inboxes)
      (when (buffer-live-p buf)
        (with-current-buffer buf
          (when (and (derived-mode-p 'assistant-inbox-mode)
                     (equal root (or assistant-inbox--root (assistant-inbox--root))))
            (ignore-errors (assistant-inbox--render-inbox threads root))))))))

(defun assistant-inbox--notify (event)
  "Schedule a refresh after a file notification EVENT.
A new thread directory also gets its own watch."
  (when (and (memq 'created (cdr event)) (file-directory-p (nth 2 event))
             (not (file-symlink-p (nth 2 event))))
    (let ((w (ignore-errors
               (file-notify-add-watch (nth 2 event) '(change) #'assistant-inbox--notify))))
      (when w (push w assistant-inbox--watches))))
  (when (timerp assistant-inbox--refresh-timer)
    (cancel-timer assistant-inbox--refresh-timer))
  (setq assistant-inbox--refresh-timer
        (run-with-timer assistant-inbox-refresh-delay nil
                        #'assistant-inbox--refresh-all)))

(defun assistant-inbox--start-watches (root)
  "Watch ROOT and its thread directories for changes."
  (assistant-inbox--stop-watches)
  (when assistant-inbox-auto-refresh
    (dolist (dir (cons root (seq-filter
                             (lambda (path) (and (file-directory-p path)
                                                 (not (file-symlink-p path))))
                             (directory-files root t "\\`[^.]" t))))
      (let ((w (ignore-errors
                 (file-notify-add-watch dir '(change) #'assistant-inbox--notify))))
        (when w (push w assistant-inbox--watches))))))

;;; Entry point

;;;###autoload
(defun assistant-inbox (&optional dir)
  "Open the assistant inbox for DIR or `assistant-inbox-directory'."
  (interactive)
  (let* ((root (assistant-inbox--root dir))
         (buffer (get-buffer-create "*Assistant Inbox*")))
    (make-directory root t)
    (with-current-buffer buffer
      (assistant-inbox-mode)
      (setq assistant-inbox--root root
            default-directory root)
      (assistant-inbox-refresh)
      (assistant-inbox--start-watches root))
    (pop-to-buffer-same-window buffer)
    buffer))

(declare-function evil-set-initial-state "evil-core" (mode state))
(declare-function evil-define-key* "evil-core" (state keymap key def &rest bindings))

(with-eval-after-load 'evil
  (evil-set-initial-state 'assistant-inbox-mode 'normal)
  (evil-set-initial-state 'assistant-inbox-thread-mode 'normal)
  (evil-set-initial-state 'assistant-inbox-reply-mode 'insert)
  (evil-define-key* '(normal motion) assistant-inbox-mode-map
    (kbd "n") #'next-line (kbd "p") #'previous-line
    (kbd "RET") #'assistant-inbox-open-thread
    [down-mouse-1] #'ignore [double-down-mouse-1] #'ignore
    [mouse-1] #'assistant-inbox-mouse-select-row
    [double-mouse-1] #'assistant-inbox-mouse-open-thread
    (kbd "r") #'assistant-inbox-reply (kbd "N") #'assistant-inbox-new-thread
    (kbd "f") #'assistant-inbox-cycle-filter (kbd "a") #'assistant-inbox-toggle-done
    (kbd "m") #'assistant-inbox-toggle-read (kbd "t") #'assistant-inbox-set-title
    (kbd "L") #'assistant-inbox-lint
    (kbd "g") #'assistant-inbox-refresh)
  (evil-define-key* '(normal motion) assistant-inbox-thread-mode-map
    (kbd "n") #'assistant-inbox-next-turn (kbd "p") #'assistant-inbox-previous-turn
    (kbd "r") #'assistant-inbox-reply (kbd "t") #'assistant-inbox-set-title
    (kbd "g") #'assistant-inbox-refresh-thread (kbd "q") #'quit-window
    (kbd "TAB") #'org-cycle
    (kbd "i") #'assistant-inbox-toggle-images))

(provide 'assistant-inbox)
;;; assistant-inbox.el ends here
