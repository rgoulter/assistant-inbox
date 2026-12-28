;;; assistant-inbox-lint.el --- Check portable discussion files -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; The linter is read-only.  It accepts the original date-slug forum layout
;; and the UUID layout, including untitled threads and metadata-free messages.

;;; Code:

(require 'assistant-inbox)

(defun assistant-inbox-lint--metadata (path &optional status)
  "Return metadata and body problems in PATH.
STATUS is non-nil for an append-only status turn."
  (let* ((text (assistant-inbox--read-file path))
         (header (assistant-inbox--header text))
         (metadata (car header))
         (body (cdr header))
         (state (cdr (assoc "STATE" metadata)))
         problems)
    (unless text (push "unreadable file" problems))
    (when (and status (not state))
      (push "status turn requires STATE" problems))
    (when (and state
               (not (member (upcase (replace-regexp-in-string "[_ ]" "-" state))
                            '("WAIT-YOU" "WAITING" "WAITING-ON-YOU" "ACTIVE" "DONE"))))
      (push (format "invalid STATE: %s" state) problems))
    (dolist (key assistant-inbox--metadata-keys)
      (when (> (seq-count (lambda (pair) (equal (car pair) key)) metadata) 1)
        (push (format "duplicate %s" key) problems)))
    (dolist (key '("AUTHOR" "TITLE"))
      (when-let* ((value (cdr (assoc key metadata))))
        (when (string-empty-p value)
          (push (format "empty %s" key) problems))))
    (when (and status (not (string-empty-p (string-trim body))))
      (push "status turn contains message text" problems))
    (when (and (not status)
               (string-match-p assistant-inbox--turn-regexp
                               (file-name-nondirectory path))
               (string-empty-p (string-trim body)))
      (push "message turn has no body" problems))
    (nreverse problems)))

(defun assistant-inbox-lint--thread (dir)
  "Return a list of (PATH . PROBLEM) pairs for thread DIR."
  (let* ((id (file-name-nondirectory (directory-file-name dir)))
         (uuid (string-match-p assistant-inbox--uuid-regexp id))
         (legacy (and (not uuid) (string-match-p "\\`[0-9]\\{8\\}-[^/]+\\'" id)))
         problems)
    (unless (or uuid legacy)
      (push (cons dir "invalid thread ID (expected UUID or legacy date-slug)") problems))
    (when (and legacy
               (not (assistant-inbox--stamp-time
                     (concat (substring id 0 8) "-000000"))))
      (push (cons dir "invalid date in legacy thread ID") problems))
    (when (and (file-exists-p (expand-file-name "opening.org" dir))
               (file-exists-p (expand-file-name "opening.md" dir)))
      (push (cons dir "both opening.org and opening.md exist") problems))
    (dolist (path (directory-files dir t "\\`[^.]"))
      (let ((name (file-name-nondirectory path)))
        (cond
         ((equal name "title")
          (unless (and (file-regular-p path) (not (file-symlink-p path))
                       (let ((text (string-trim (or (assistant-inbox--read-file path) ""))))
                         (and (not (string-empty-p text))
                              (not (string-match-p "[\n\r]" text)))))
            (push (cons path "title must be a nonempty single-line file") problems)))
         ((member name '("opening.org" "opening.md"))
          (if (and (file-regular-p path) (not (file-symlink-p path)))
              (dolist (problem (assistant-inbox-lint--metadata path))
                (push (cons path problem) problems))
            (push (cons path "opening must be a regular file") problems)))
         ((string-match assistant-inbox--turn-regexp name)
          (let ((stamp (match-string 1 name))
                (author (match-string 2 name))
                (status (match-string 3 name)))
            (unless (assistant-inbox--stamp-time stamp)
              (push (cons path "invalid timestamp") problems))
            (unless (string-match-p "\\`[[:alnum:]_-]+\\'" author)
              (push (cons path "invalid author ID") problems))
            (if (and (file-regular-p path) (not (file-symlink-p path)))
                (dolist (problem (assistant-inbox-lint--metadata path status))
                  (push (cons path problem) problems))
              (push (cons path "turn must be a regular file") problems))))
         ((string-match-p "\\.\\(?:org\\|md\\)\\'" name)
          (push (cons path "invalid turn filename") problems)))))
    (nreverse problems)))

(defun assistant-inbox-lint-root (root)
  "Return human-readable problems under ROOT without modifying files."
  (let* ((root (assistant-inbox--root root))
         problems)
    (unless (file-directory-p root)
      (user-error "Discussion directory does not exist: %s" root))
    (dolist (path (directory-files root t "\\`[^.]"))
      (cond
       ((file-symlink-p path)
        (let* ((target (file-symlink-p path))
               (dir (expand-file-name target root)))
          (unless (and (string-match-p assistant-inbox--uuid-regexp target)
                       (file-directory-p dir)
                       (not (file-symlink-p dir)))
            (push (cons path "alias must point directly to a local UUID thread")
                  problems))))
       ((file-directory-p path)
        (setq problems (nconc (nreverse (assistant-inbox-lint--thread path))
                              problems)))))
    (mapcar (lambda (problem)
              (format "%s: %s" (file-relative-name (car problem) root) (cdr problem)))
            (nreverse problems))))

;;;###autoload
(defun assistant-inbox-lint (&optional root)
  "Report portable discussion format errors for ROOT."
  (interactive (list (or assistant-inbox--root assistant-inbox--thread-root
                         (read-directory-name "Discussion directory: "
                                              assistant-inbox-directory))))
  (let ((problems (assistant-inbox-lint-root (or root assistant-inbox-directory))))
    (if problems
        (with-output-to-temp-buffer "*Assistant Inbox Lint*"
          (princ (string-join problems "\n"))
          (princ "\n"))
      (message "Discussion lint passed"))
    problems))

(defun assistant-inbox-lint-batch (root)
  "Lint ROOT and exit with a failing status if problems are found."
  (let ((problems (assistant-inbox-lint-root root)))
    (dolist (problem problems) (princ (concat problem "\n")))
    (unless problems (princ "Discussion lint passed\n"))
    (kill-emacs (if problems 1 0))))

(provide 'assistant-inbox-lint)
;;; assistant-inbox-lint.el ends here
