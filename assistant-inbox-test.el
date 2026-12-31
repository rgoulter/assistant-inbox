;;; assistant-inbox-test.el --- ERT tests for assistant-inbox -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run from the package directory:
;;   emacs --batch -Q -l assistant-inbox.el -l assistant-inbox-test.el \
;;     -f ert-run-tests-batch-and-exit

;;; Code:

(require 'ert)
(require 'assistant-inbox)

(defconst assistant-inbox-test--samples
  (expand-file-name "test-fixtures"
                    (file-name-directory (or load-file-name buffer-file-name default-directory)))
  "Sample threads shipped with the package.")

(defmacro assistant-inbox-test--with-copy (&rest body)
  "Run BODY with a fresh copy of the sample threads as the inbox root.
The root is bound to `root', and the user is Alex."
  (declare (indent 0) (debug t))
  `(let* ((root (file-name-as-directory (make-temp-file "assistant-inbox-test" t)))
          (assistant-inbox-directory root)
          (assistant-inbox-state-file nil)
          (assistant-inbox-user "Alex")
          (assistant-inbox-auto-refresh nil))
     (unwind-protect
         (progn
           (copy-directory assistant-inbox-test--samples root nil t t)
           ,@body)
       (dolist (buf (buffer-list))
         (when (string-match-p "\\`\\*Assistant" (buffer-name buf))
           (with-current-buffer buf (set-buffer-modified-p nil))
           (kill-buffer buf)))
       (delete-directory root t))))

(defun assistant-inbox-test--thread (root id)
  "Return the thread plist for ID under ROOT."
  (assistant-inbox-read-thread (expand-file-name id root)))

(defun assistant-inbox-test--ids (threads)
  "Return the ids of THREADS."
  (mapcar (lambda (th) (plist-get th :id)) threads))

(defun assistant-inbox-test--snapshot (dir)
  "Return an alist of file name to contents and mtime under DIR."
  (mapcar (lambda (f)
            (list f
                  (with-temp-buffer (insert-file-contents-literally f) (buffer-string))
                  (file-attribute-modification-time (file-attributes f))))
          (seq-filter #'file-regular-p (directory-files-recursively dir "."))))

(ert-deftest assistant-inbox-test-parse-filenames ()
  (dolist (case '(("20250102-220500.morgan.org" "20250102-220500" "morgan" nil)
                  ("20250102-223000.morgan.md" "20250102-223000" "morgan" nil)
                  ("20250102-230000.alex.status.org" "20250102-230000" "alex" t)))
    (should (string-match assistant-inbox--turn-regexp (car case)))
    (should (equal (match-string 1 (car case)) (nth 1 case)))
    (should (equal (match-string 2 (car case)) (nth 2 case)))
    (should (eq (and (match-string 3 (car case)) t) (nth 3 case))))
  (dolist (bad '("opening.org" "opening.md" "20250102.morgan.org"
                 "20250102-220500.org" "notes.txt" ".draft.alex.org"))
    (should-not (string-match-p assistant-inbox--turn-regexp bad)))
  (assistant-inbox-test--with-copy
    (should (equal (assistant-inbox--turn-files
                    (expand-file-name "20250102-design-review" root))
                   '("20250102-220500.morgan.org"
                     "20250102-221100.alex.org"
                     "20250102-221800.casey.org")))))

(ert-deftest assistant-inbox-test-thread-status ()
  (assistant-inbox-test--with-copy
    (let ((ch (assistant-inbox-test--thread root "20250102-design-review"))
          (rq (assistant-inbox-test--thread root "20250102-release-checklist"))
          (jj (assistant-inbox-test--thread root "20250102-installation-guide"))
          (blog (assistant-inbox-test--thread root "20250101-book-club")))
      (should (eq (plist-get ch :state) 'wait-you))
      (should (equal (plist-get ch :waiting-on) "Alex"))
      (should (equal (plist-get ch :title) "Design review"))
      (should (equal (plist-get ch :participants) '("Alex" "Morgan" "Casey")))
      (should (= (length (plist-get ch :messages)) 3))
      (should (eq (plist-get rq :state) 'wait-you))
      (should (equal (plist-get rq :title) "Release checklist"))
      (should (eq (plist-get jj :state) 'active))
      (should (equal (plist-get jj :waiting-on) "Morgan"))
      (should-not (assistant-inbox-waiting-on-you-p jj))
      (should (assistant-inbox-waiting-on-you-p ch))
      (should (eq (plist-get blog :state) 'done))
      ;; Newest thread update first.
      (should (equal (assistant-inbox-test--ids (assistant-inbox-threads root))
                     '("20250102-release-checklist"
                       "20250102-design-review"
                       "20250102-installation-guide"
                       "20250101-book-club"))))))

(ert-deftest assistant-inbox-test-unread-is-local ()
  (assistant-inbox-test--with-copy
    (let* ((dir (expand-file-name "20250102-design-review" root))
           (before (assistant-inbox-test--snapshot dir))
           (ch (assistant-inbox-read-thread dir)))
      (should (assistant-inbox-thread-unread-p ch root))
      (assistant-inbox-mark-read ch root)
      (should-not (assistant-inbox-thread-unread-p (assistant-inbox-read-thread dir) root))
      (should (file-exists-p (expand-file-name ".assistant-inbox-state.eld" root)))
      (assistant-inbox-mark-unread ch root)
      (should (assistant-inbox-thread-unread-p (assistant-inbox-read-thread dir) root))
      ;; Marking read and unread never touches the shared turn files.
      (should (equal before (assistant-inbox-test--snapshot dir)))
      ;; A newer message makes a read thread unread again.
      (assistant-inbox-mark-read ch root)
      (with-temp-file (expand-file-name "20991231-235959.casey.org" dir)
        (insert "One more thought.\n"))
      (should (assistant-inbox-thread-unread-p (assistant-inbox-read-thread dir) root)))))

(ert-deftest assistant-inbox-test-invalid-read-state ()
  (assistant-inbox-test--with-copy
    (let* ((state-file (assistant-inbox--state-path root))
           (thread (assistant-inbox-test--thread root "20250102-design-review"))
           (warnings nil))
      (dolist (invalid '("42" "(" "(\"wrong\")" "((\"id\" . 42))"
                         "() trailing-garbage"))
        (with-temp-file state-file
          (insert invalid))
        (cl-letf (((symbol-function 'display-warning)
                   (lambda (_type message &rest _args)
                     (push message warnings))))
          (should (assistant-inbox-thread-unread-p thread root))
          (assistant-inbox-mark-read thread root)
          (should-not (assistant-inbox-thread-unread-p thread root)))
        (should (string-match-p "Ignoring invalid read-state file"
                                (car warnings)))
        (should (equal (assistant-inbox--load-state root)
                       (list (cons (plist-get thread :id)
                                   (plist-get thread :latest)))))))))

(ert-deftest assistant-inbox-test-filters ()
  (assistant-inbox-test--with-copy
    (let ((threads (assistant-inbox-threads root)))
      (should (= (length (assistant-inbox-filter-threads threads 'all root)) 4))
      (should (equal (sort (assistant-inbox-test--ids
                            (assistant-inbox-filter-threads threads 'waiting root))
                           #'string<)
                     '("20250102-design-review" "20250102-release-checklist")))
      (should (= (length (assistant-inbox-filter-threads threads 'unread root)) 4))
      (should (equal (assistant-inbox-test--ids
                      (assistant-inbox-filter-threads threads 'done root))
                     '("20250101-book-club")))
      (assistant-inbox-mark-read (assistant-inbox-test--thread root "20250101-book-club") root)
      (should (= (length (assistant-inbox-filter-threads (assistant-inbox-threads root) 'unread root)) 3)))))

(defun assistant-inbox-test--goto (id)
  "Move to the inbox line for thread ID."
  (goto-char (point-min))
  (while (and (not (eobp))
              (not (equal (plist-get (tabulated-list-get-id) :id) id)))
    (forward-line 1))
  (should (equal (plist-get (tabulated-list-get-id) :id) id)))

(ert-deftest assistant-inbox-test-inbox-buffer-and-done ()
  (assistant-inbox-test--with-copy
    (let ((inbox (assistant-inbox root)))
      (with-current-buffer inbox
        (should (derived-mode-p 'assistant-inbox-mode))
        (should (= (length tabulated-list-entries) 4))
        (let ((header (substring-no-properties header-line-format)))
          (should (string-match-p "4 unread" header))
          (should (string-match-p "2 waiting on you" header)))
        (should (string-match-p "WAIT YOU" (buffer-string)))
        (should (string-match-p "●" (buffer-string)))
        ;; Cycle filters: All -> Waiting on you -> Unread -> Done -> All.
        (assistant-inbox-cycle-filter)
        (should (eq assistant-inbox--filter 'waiting))
        (should (= (length tabulated-list-entries) 2))
        (assistant-inbox-cycle-filter)
        (should (eq assistant-inbox--filter 'unread))
        (assistant-inbox-cycle-filter)
        (should (eq assistant-inbox--filter 'done))
        (should (= (length tabulated-list-entries) 1))
        (assistant-inbox-cycle-filter)
        (should (eq assistant-inbox--filter 'all))
        ;; Toggle read on the blog thread.
        (assistant-inbox-test--goto "20250101-book-club")
        (assistant-inbox-toggle-read)
        (should-not (assistant-inbox-thread-unread-p
                     (assistant-inbox-test--thread root "20250101-book-club") root))
        ;; Mark the jj thread done by appending a status turn, then reopen it.
        (assistant-inbox-test--goto "20250102-installation-guide")
        (let ((dir (expand-file-name "20250102-installation-guide" root)))
          (assistant-inbox-toggle-done)
          (let ((jj (assistant-inbox-read-thread dir)))
            (should (eq (plist-get jj :state) 'done))
            (should (= (length (plist-get jj :messages)) 1))
            (should (seq-some (lambda (turn) (plist-get turn :status-turn))
                              (plist-get jj :turns))))
          (assistant-inbox-mark-read (assistant-inbox-read-thread dir) root)
          (assistant-inbox-test--goto "20250102-installation-guide")
          (assistant-inbox-toggle-done)
          (let ((jj (assistant-inbox-read-thread dir)))
            (should (eq (plist-get jj :state) 'active))
            ;; Status turns do not make a read thread unread.
            (should-not (assistant-inbox-thread-unread-p jj root))))))))

(ert-deftest assistant-inbox-test-thread-rendering ()
  (assistant-inbox-test--with-copy
    (let* ((dir (expand-file-name "20250102-design-review" root))
           (before (assistant-inbox-test--snapshot dir))
           (buf (assistant-inbox-show-thread dir root)))
      (with-current-buffer buf
        (should (derived-mode-p 'assistant-inbox-thread-mode))
        (should (derived-mode-p 'org-mode))
        (should buffer-read-only)
        (should (file-equal-p default-directory dir))
        (should (file-exists-p (expand-file-name "./workflow-diagram.png")))
        (let ((text (buffer-string)))
          (should (string-match-p "Design review" text))
          (should (string-match-p "WAIT YOU" text))
          (should (string-match-p "waiting on Alex" text))
          (should (string-match-p "^\\* Opening" text))
          (should (string-match-p "^\\* Morgan  ·  2025-01-02 22:05   NEW " text))
          (should (string-match-p "^\\* Alex  ·  2025-01-02 22:11   NEW " text))
          (should (string-match-p "^\\* Casey  ·  2025-01-02 22:18   NEW " text))
          (should (string-match-p "\\[\\[file:\\./workflow-diagram\\.png\\]\\]" text))
          (should (string-match-p "#\\+ATTR_ORG: :width 700" text))
          (should (string-match-p "#\\+BEGIN_SRC python" text))
          ;; Turn keywords are not repeated in the joined view.
          (should-not (string-match-p "#\\+STATE" text)))
        (should (= (length (assistant-inbox--turn-positions)) 4))
        (should (eq (lookup-key (current-local-map) (kbd "r")) #'assistant-inbox-reply))
        (should (eq (key-binding (kbd "TAB")) (lookup-key org-mode-map (kbd "TAB")))))
      ;; Opening marks the thread read without changing shared files.
      (should-not (assistant-inbox-thread-unread-p (assistant-inbox-read-thread dir) root))
      (should (equal before (assistant-inbox-test--snapshot dir)))
      ;; Reopening after reading shows no NEW badges.
      (kill-buffer buf)
      (with-current-buffer (assistant-inbox-show-thread dir root)
        (should-not (string-match-p " NEW " (buffer-string)))))))

(ert-deftest assistant-inbox-test-open-at-first-unread ()
  (assistant-inbox-test--with-copy
    (let* ((dir (expand-file-name "20250102-design-review" root))
           (thread (assistant-inbox-read-thread dir)))
      (dolist (case '((nil 1)
                      ("20250102-220500.morgan.org" 2)
                      ("20250102-221100.alex.org" 3)
                      ("20250102-221800.casey.org" 3)))
        ;; assemble: establish the read marker before opening the thread.
        (assistant-inbox--set-last-read thread (car case) root)
        ;; act: open the discussion using the inbox's RET command.
        (assistant-inbox root)
        (assistant-inbox-test--goto "20250102-design-review")
        (call-interactively (key-binding (kbd "RET")))
        (let ((buf (current-buffer)))
          (with-current-buffer buf
            ;; assert: the first unread (or newest read) turn is selected.
            (should (= (point) (nth (cadr case)
                                    (assistant-inbox--turn-positions))))
            (should (= (window-start (get-buffer-window buf)) (point))))
          (should-not (assistant-inbox-thread-unread-p thread root))
          (kill-buffer buf))))))

(defun assistant-inbox-test--click (position &optional double window)
  "Dispatch synthetic mouse events at POSITION in WINDOW (or selected window).
When DOUBLE is non-nil, dispatch a double-click."
  (let ((posn (list (or window (selected-window)) position '(0 . 0) 0)))
    (execute-kbd-macro
     (if double
         (vector (list 'double-down-mouse-1 posn 2)
                 (list 'double-mouse-1 posn 2))
       (vector (list 'down-mouse-1 posn)
               (list 'mouse-1 posn))))))

(defun assistant-inbox-test--check-mouse-navigation ()
  "Check the inbox mouse commands using a fresh sample inbox."
  (assistant-inbox-test--with-copy
    (let* ((id "20250102-design-review")
           (thread (assistant-inbox-test--thread root id)))
      (assistant-inbox--set-last-read thread "20250102-220500.morgan.org" root)
      (let* ((inbox (assistant-inbox root))
             (row-position (save-excursion
                             (assistant-inbox-test--goto id)
                             (+ (point) 15))))
        ;; A single click selects the clicked row, leaving its thread unread.
        (goto-char (point-min))
        (assistant-inbox-test--click row-position)
        (should (eq (current-buffer) inbox))
        (should (equal (plist-get (tabulated-list-get-id) :id) id))
        (should (assistant-inbox-thread-unread-p thread root))
        ;; Clicking below the last row must not open the selected thread.
        (assistant-inbox-test--click (point-max) t)
        (should (eq (current-buffer) inbox))
        (should (assistant-inbox-thread-unread-p thread root))
        ;; Double-click uses the event's row instead of wherever point was.
        (goto-char (point-min))
        (assistant-inbox-test--click row-position t)
        (should (derived-mode-p 'assistant-inbox-thread-mode))
        (should (equal assistant-inbox--thread-dir (plist-get thread :dir)))
        (should (= (point) (nth 2 (assistant-inbox--turn-positions))))
        (should-not (assistant-inbox-thread-unread-p thread root))
        ;; A double-click in the other window also works, reopening a read
        ;; thread at its newest turn instead of its first unread turn.
        (let ((inbox-window (get-buffer-window inbox)))
          (should (window-live-p inbox-window))
          (assistant-inbox-test--click row-position t inbox-window))
        (should (derived-mode-p 'assistant-inbox-thread-mode))
        (should (= (point) (nth 3 (assistant-inbox--turn-positions))))))))

(ert-deftest assistant-inbox-test-mouse-navigation ()
  (assistant-inbox-test--check-mouse-navigation))

(ert-deftest assistant-inbox-test-open-without-turns ()
  (assistant-inbox-test--with-copy
    (let ((dir (expand-file-name "opening-only" root)))
      (make-directory dir t)
      ;; assemble: a legacy discussion with only an opening.
      (with-temp-file (expand-file-name "opening.org" dir)
        (insert "#+TITLE: Opening only\n\nA question.\n"))
      ;; act: open a discussion without any timestamped turns.
      (with-current-buffer (assistant-inbox-show-thread dir root)
        ;; assert: the opening is accessible from the beginning.
        (should (= (point) (point-min)))
        (should (string-match-p "A question" (buffer-string)))))))

(ert-deftest assistant-inbox-test-refresh-preserves-reader-position ()
  (assistant-inbox-test--with-copy
    (let* ((dir (expand-file-name "20250102-design-review" root))
           (buf (assistant-inbox-show-thread dir root)))
      (with-current-buffer buf
        ;; assemble: move into an earlier turn rather than the initial target.
        (goto-char (+ 5 (car (assistant-inbox--turn-positions))))
        (let ((pos (point)))
          ;; act: refresh the open reader.
          (assistant-inbox-refresh-thread)
          ;; assert: refresh does not use the opening navigation rule.
          (should (= (point) pos)))))))

(ert-deftest assistant-inbox-test-thread-hides-line-numbers-after-parent-hooks ()
  (assistant-inbox-test--with-copy
    (let* ((org-mode-hook (cons (lambda () (display-line-numbers-mode 1))
                                org-mode-hook))
           (dir (expand-file-name "20250102-design-review" root)))
      ;; Doom can enable line numbers in its parent mode hooks.  Opening and
      ;; reopening a discussion must hide them after those hooks have run.
      (dotimes (_ 2)
        (with-current-buffer (assistant-inbox-show-thread dir root)
          (should-not display-line-numbers-mode)
          (should-not display-line-numbers))))))

(ert-deftest assistant-inbox-test-sticky-author ()
  (assistant-inbox-test--with-copy
    (let ((buf (assistant-inbox-show-thread
                (expand-file-name "20250102-design-review" root) root)))
      (with-current-buffer buf
        (should-not display-line-numbers-mode)
        (should (equal header-line-format '(:eval (assistant-inbox--sticky-author))))
        (let ((positions (assistant-inbox--turn-positions)))
          (should-not (assistant-inbox--author-at (point-min)))
          (setq positions (cdr positions))
          (dolist (author '("Morgan" "Alex" "Casey"))
            (let ((header (pop positions)))
              ;; Author survives past the header, including into body lines.
              (goto-char header)
              (should (equal (assistant-inbox--author-at (point)) author))
              (forward-line 1)
              (should (equal (assistant-inbox--author-at (point)) author))
              (set-window-start (get-buffer-window buf) (point) t)
              (should (equal (string-trim (assistant-inbox--sticky-author)) author))))
          (should (equal (assistant-inbox--author-at (point-max)) "Casey")))))))

(ert-deftest assistant-inbox-test-author-colours-survive-fontification ()
  (assistant-inbox-test--with-copy
    (let* ((assistant-inbox-author-faces
            '(("Morgan" . assistant-inbox-author-1)
              ("Alex" . assistant-inbox-author-2)
              ("Casey" . assistant-inbox-author-3)))
           (dir (expand-file-name "20250102-design-review" root))
           (buf (assistant-inbox-show-thread dir root)))
      (with-current-buffer buf
        (dotimes (_ 2)
          (font-lock-ensure)
          (let ((positions (cdr (assistant-inbox--turn-positions))))
            (dolist (author '("Morgan" "Alex" "Casey"))
              (let* ((pos (+ 2 (pop positions)))
                     (face (assistant-inbox--author-face author)))
                (should (eq (get-char-property pos 'face) face))
                (set-window-start (get-buffer-window buf) pos t)
                (should (memq face (get-text-property
                                    0 'face (assistant-inbox--sticky-author)))))))
          (assistant-inbox-render-thread (assistant-inbox-read-thread dir) nil))))))

(ert-deftest assistant-inbox-test-markdown-turns ()
  (assistant-inbox-test--with-copy
    (let ((buf (assistant-inbox-show-thread
                (expand-file-name "20250102-release-checklist" root) root)))
      (with-current-buffer buf
        (should (string-match-p "Release checklist" (buffer-string)))
        (should (string-match-p "#\\+BEGIN_EXAMPLE" (buffer-string)))
        (should (string-match-p "Start with the smoke test" (buffer-string)))
        (should (string-match-p "^\\* Casey" (buffer-string)))))))

(ert-deftest assistant-inbox-test-reply-posting ()
  (assistant-inbox-test--with-copy
    (let* ((dir (file-name-as-directory (expand-file-name "20250102-design-review" root)))
           (before (assistant-inbox-test--snapshot dir))
           (viewer (assistant-inbox-show-thread dir root))
           (composer (assistant-inbox-compose-reply dir)))
      (with-current-buffer composer
        (should (derived-mode-p 'assistant-inbox-reply-mode))
        (should (string-match-p "C-c C-c post turn" (substring-no-properties header-line-format)))
        (should (equal (buffer-string) ""))
        (assistant-inbox-set-waiting-on "Casey")
        (should (equal (buffer-string) ""))
        (insert "Keep the header simple, and add a status label.\n")
        ;; An unsent draft shows as DRAFT.
        (should (plist-get (assistant-inbox-read-thread dir) :draft))
        (assistant-inbox-post-reply))
      (should-not (buffer-live-p composer))
      (let* ((turns (assistant-inbox--turn-files dir))
             (new (car (last turns))))
        (should (= (length turns) 4))
        (should (string-match-p "\\`[0-9]\\{8\\}-[0-9]\\{6\\}\\.alex\\.org\\'" new))
        (let ((text (assistant-inbox--read-file (expand-file-name new dir))))
          (should (string-match-p "#\\+WAITING_ON: Casey" text))
          (should (string-match-p "add a status label" text))))
      ;; Earlier turns are untouched.
      (dolist (entry before)
        (should (equal (nth 1 entry)
                       (with-temp-buffer
                         (insert-file-contents-literally (nth 0 entry))
                         (buffer-string)))))
      (let ((ch (assistant-inbox-read-thread dir)))
        (should (equal (plist-get ch :waiting-on) "Casey"))
        (should-not (plist-get ch :draft)))
      (with-current-buffer viewer
        (should (string-match-p "add a status label" (buffer-string)))
        (should (string-match-p "^\\* Alex  ·  .*NEW" (buffer-string)))))))

(ert-deftest assistant-inbox-test-full-name-author ()
  (assistant-inbox-test--with-copy
    (let* ((assistant-inbox-user "Jane McDonald")
           (dir (assistant-inbox-new-thread)))
      (insert "Hello from Jane.")
      (assistant-inbox-post-reply)
      (let* ((thread (assistant-inbox-read-thread dir))
             (turn (car (plist-get thread :messages))))
        (should (string-suffix-p ".jane-mcdonald.org" (plist-get turn :file)))
        (should (equal (plist-get turn :author) "Jane McDonald"))
        (should (equal (plist-get thread :participants) '("Jane McDonald")))
        (should (eq (plist-get thread :state) 'active))
        (should (string-match-p "^\\* Jane McDonald" (buffer-string))))
      ;; External callers of the writer also retain a transformed author name.
      (let* ((file (assistant-inbox-write-turn dir "Hello." "Alex.Smith"))
             (turn (assistant-inbox--parse-turn dir (file-name-nondirectory file))))
        (should (string-suffix-p ".alex-smith.org" file))
        (should (equal (plist-get turn :author) "Alex.Smith"))
        (should (equal (plist-get turn :body) "Hello.\n")))
      (should-error (assistant-inbox-write-turn dir "Hello." "Bad\nName")
                    :type 'user-error)
      (should-not (assistant-inbox-lint-root root)))))

(ert-deftest assistant-inbox-test-write-never-clobbers ()
  (assistant-inbox-test--with-copy
    (let* ((dir (expand-file-name "20250102-installation-guide" root))
           (a (assistant-inbox-write-turn dir "first"))
           (b (assistant-inbox-write-turn dir "second"))
           (c (assistant-inbox-write-turn dir "third")))
      (should-not (equal a b))
      (should-not (equal b c))
      (should (equal (assistant-inbox--read-file a) "first\n"))
      (should (equal (assistant-inbox--read-file b) "second\n"))
      (should (string< (file-name-nondirectory a) (file-name-nondirectory b)))
      (should (string< (file-name-nondirectory b) (file-name-nondirectory c)))
      (should-not (seq-some (lambda (f) (string-prefix-p ".assistant-inbox-turn-" f))
                            (directory-files dir))))))

(ert-deftest assistant-inbox-test-write-after-future-turn ()
  (assistant-inbox-test--with-copy
    (let* ((dir (expand-file-name "20250102-installation-guide" root))
           (future "20991231-235957.morgan.org")
           (future-path (expand-file-name future dir)))
      (with-temp-file future-path
        (insert "Future turn.\n"))
      ;; Bound the number of formatting calls: a second-by-second scan from
      ;; the present would never finish this test.
      (let ((calls 0)
            (format-time (symbol-function 'format-time-string)))
        (cl-letf (((symbol-function 'format-time-string)
                   (lambda (&rest args)
                     (setq calls (1+ calls))
                     (should (< calls 20))
                     (apply format-time args))))
          (let ((posted (assistant-inbox-write-turn dir "Reply." "alex")))
            (should (string< future (file-name-nondirectory posted)))
            (should (equal (assistant-inbox--read-file posted) "Reply.\n"))
            (should (equal (assistant-inbox--read-file future-path)
                           "Future turn.\n"))))))))

(ert-deftest assistant-inbox-test-discard-reply ()
  (assistant-inbox-test--with-copy
    (let* ((dir (expand-file-name "20250102-installation-guide" root))
           (before (assistant-inbox-test--snapshot dir))
           (composer (assistant-inbox-compose-reply dir)))
      (with-current-buffer composer
        (goto-char (point-max))
        (insert "draft text")
        (assistant-inbox-discard-reply))
      (should-not (buffer-live-p composer))
      (should (equal before (assistant-inbox-test--snapshot dir))))))

(ert-deftest assistant-inbox-test-new-thread ()
  (assistant-inbox-test--with-copy
    (let* ((dir (assistant-inbox-new-thread))
           (id (file-name-nondirectory (directory-file-name dir))))
      (should (string-match-p assistant-inbox--uuid-regexp id))
      (should (derived-mode-p 'assistant-inbox-reply-mode))
      (should (equal (buffer-string) ""))
      (should-not (file-exists-p (expand-file-name "opening.org" dir)))
      (insert "Monitor choice: 4K or 5K?")
      (assistant-inbox-post-reply)
      (let ((th (assistant-inbox-read-thread dir)))
        (should (equal (plist-get th :title) "Monitor choice: 4K or 5K?"))
        (should (eq (plist-get th :state) 'active))
        (should (equal (plist-get th :participants) '("Alex")))
        (should (= (length (plist-get th :messages)) 1)))
      (should (derived-mode-p 'assistant-inbox-thread-mode))
      (assistant-inbox-set-title "Monitor choice")
      (should (equal (file-symlink-p (expand-file-name "monitor-choice" root)) id))
      (should (equal (plist-get (assistant-inbox-read-thread
                                 (expand-file-name "monitor-choice" root)) :id)
                     id))
      (should (equal (plist-get (assistant-inbox-read-thread dir) :title)
                     "Monitor choice"))
      (should (= (length (assistant-inbox-threads root)) 5))
      ;; A discarded new thread does not leave an empty directory behind.
      (let ((other (assistant-inbox-new-thread)))
        (should-not (equal dir other))
        (assistant-inbox-discard-reply)
        (should-not (file-exists-p other))))))

(ert-deftest assistant-inbox-test-title-fallback ()
  (assistant-inbox-test--with-copy
    (let* ((dir (assistant-inbox-new-thread))
           (words (make-list 31 "word")))
      (insert (string-join words " "))
      (assistant-inbox-post-reply)
      (should (equal (plist-get (assistant-inbox-read-thread dir) :title)
                     (concat (string-join (seq-take words 30) " ") "…")))
      (assistant-inbox-set-title "A discussion")
      (assistant-inbox-set-title "A renamed discussion")
      (should (equal (file-truename (expand-file-name "a-discussion" root))
                     (file-truename (expand-file-name "a-renamed-discussion" root))))
      (should (= (length (assistant-inbox-threads root)) 5)))))

(ert-deftest assistant-inbox-test-relative-stamps-and-pills ()
  (let ((now (assistant-inbox--stamp-time "20261228-120000")))
    (should (equal (assistant-inbox--relative-stamp "20261228-115950" now) "just now"))
    (should (equal (assistant-inbox--relative-stamp "20261228-115700" now) "3 mins ago"))
    (should (equal (assistant-inbox--relative-stamp "20261228-091500" now) "09:15"))
    (should (equal (assistant-inbox--relative-stamp "20261227-120000" now) "2026-12-27"))
    (should-not (assistant-inbox--stamp-time "20260230-120000")))
  (dolist (state '(wait-you active draft done))
    (should (= (length (assistant-inbox--pill (list :state state))) 10))))

(ert-deftest assistant-inbox-test-body-keywords-stay-body ()
  (assistant-inbox-test--with-copy
    (let* ((dir (assistant-inbox-new-thread))
           (body "#+STATE: DONE\n\nAn example, not actual metadata."))
      (assistant-inbox-set-waiting-on "Casey")
      (insert body)
      (assistant-inbox-post-reply)
      (let* ((th (assistant-inbox-read-thread dir))
             (turn (car (plist-get th :messages))))
        (should (eq (plist-get th :state) 'active))
        (should (equal (plist-get turn :waiting-on) "Casey"))
        (should (equal (string-trim-right (plist-get turn :body)) body))))))

(ert-deftest assistant-inbox-test-new-turn-hook ()
  (assistant-inbox-test--with-copy
    (let* ((received nil)
           (assistant-inbox-new-turn-hook
            (list (lambda (thread turn)
                    (push (list (plist-get thread :id)
                                (plist-get turn :file)
                                (plist-get turn :author))
                          received))))
           (id "20250102-design-review")
           (dir (expand-file-name id root))
           (inbox (assistant-inbox root)))
      ;; The initial scan and manual mark-unread must not notify history.
      (should-not received)
      (assistant-inbox-mark-read (assistant-inbox-read-thread dir) root)
      (assistant-inbox-mark-unread (assistant-inbox-read-thread dir) root)
      (with-current-buffer inbox (assistant-inbox-refresh))
      (should-not received)
      ;; Multiple new turns may arrive during one refresh.  Exclude our own
      ;; replies (case-insensitively) and status turns.
      (dolist (entry '(("20990101-000000.casey.org" . "New turn.")
                       ("20990101-000001.alex.org" . "#+AUTHOR: ALEX\n\nMy reply.")
                       ("20990101-000002.casey.status.org" . "#+STATE: DONE\n")
                       ("20990101-000003.morgan.org" . "Another turn.")))
        (with-temp-file (expand-file-name (car entry) dir)
          (insert (cdr entry) "\n")))
      (with-current-buffer inbox (assistant-inbox-refresh))
      (should (equal (nreverse received)
                     (list (list id "20990101-000000.casey.org" "Casey")
                           (list id "20990101-000003.morgan.org" "Morgan"))))
      (should (assistant-inbox-thread-unread-p (assistant-inbox-read-thread dir) root))
      ;; Neither the next refresh nor an edit to a known turn is new.
      (setq received nil)
      (with-temp-file (expand-file-name "20990101-000003.morgan.org" dir)
        (insert "Edited.\n"))
      (with-current-buffer inbox (assistant-inbox-refresh))
      (should-not received)
      ;; A newly created thread is eligible, too.
      (let ((new-dir (expand-file-name "new-thread" root)))
        (make-directory new-dir)
        (with-temp-file (expand-file-name "20990101-000004.casey.org" new-dir)
          (insert "A new thread.\n"))
        (with-current-buffer inbox (assistant-inbox-refresh))
        (should (equal received '(("new-thread" "20990101-000004.casey.org" "Casey"))))
        (setq received nil)
        ;; If the reader has already seen a new file, it is not unread.
        (with-temp-file (expand-file-name "20990101-000005.casey.org" new-dir)
          (insert "Already read.\n"))
        (assistant-inbox-mark-read (assistant-inbox-read-thread new-dir) root)
        (with-current-buffer inbox (assistant-inbox-refresh))
        (should-not received)
        (assistant-inbox-mark-unread (assistant-inbox-read-thread new-dir) root)
        (with-current-buffer inbox (assistant-inbox-refresh))
        (should-not received)
        ;; Reopening the inbox establishes a new baseline, without replay.
        (assistant-inbox root)
        (should-not received)))))

(ert-deftest assistant-inbox-test-new-turn-hook-before-reader-refresh ()
  (assistant-inbox-test--with-copy
    (let* ((received nil)
           (assistant-inbox-new-turn-hook
            (list (lambda (_thread turn) (push (plist-get turn :file) received))))
           (state-dir (make-temp-file "assistant-inbox-state-test" t))
           (assistant-inbox-state-file (expand-file-name "state.eld" state-dir))
           (id "20250102-design-review")
           (dir (expand-file-name id root))
           (inbox (assistant-inbox root)))
      (unwind-protect
          (progn
            (assistant-inbox-test--goto id)
            (assistant-inbox-open-thread)
            (with-temp-file (expand-file-name "20990101-000000.casey.org" dir)
              (insert "A new turn in an open reader.\n"))
            (assistant-inbox--refresh-all)
            (should (equal received '("20990101-000000.casey.org")))
            (should-not (assistant-inbox-thread-unread-p (assistant-inbox-read-thread dir) root))
            ;; A read-state file outside the watched root cannot trigger a
            ;; second refresh.  The same refresh must render the final state.
            (with-current-buffer inbox
              (should (string-match-p "3 unread" header-line-format))
              (let ((entry (seq-find (lambda (e) (equal (plist-get (car e) :id) id))
                                     tabulated-list-entries)))
                (should (equal (aref (cadr entry) 0) " "))))
            (assistant-inbox--refresh-all)
            (should (= (length received) 1)))
        (delete-directory state-dir t)))))

(ert-deftest assistant-inbox-test-file-notify ()
  (assistant-inbox-test--with-copy
    (let* ((received nil)
           (assistant-inbox-new-turn-hook
            (list (lambda (_thread turn) (push (plist-get turn :file) received))))
           (assistant-inbox-auto-refresh t)
           (assistant-inbox-refresh-delay 0.05))
      (let ((inbox (assistant-inbox root)))
        (skip-unless assistant-inbox--watches)
        (with-temp-file (expand-file-name "20991231-000000.casey.org"
                                         (expand-file-name "20250101-book-club" root))
          (insert "#+STATE: WAIT-YOU\n\nOne more question.\n"))
        (let ((deadline (+ (float-time) 5))
              (seen nil))
          (while (and (not seen) (< (float-time) deadline))
            (read-event nil nil 0.1)
            (setq seen (with-current-buffer inbox
                         (save-excursion
                           (goto-char (point-min))
                           (re-search-forward "WAIT YOU +Book club" nil t))))))
        (with-current-buffer inbox
          (goto-char (point-min))
          (should (re-search-forward "WAIT YOU +Book club" nil t)))
        (should (equal received '("20991231-000000.casey.org")))
        (with-temp-file (expand-file-name "20991231-000000.casey.org"
                                         (expand-file-name "20250101-book-club" root))
          (insert "#+STATE: ACTIVE\n\nEdited question.\n"))
        (let ((deadline (+ (float-time) 5))
              (changed nil))
          (while (and (not changed) (< (float-time) deadline))
            (read-event nil nil 0.1)
            (setq changed (with-current-buffer inbox
                            (not (string-match-p "WAIT YOU +Book club" (buffer-string))))))
          (should changed))
        (should (equal received '("20991231-000000.casey.org")))
        (assistant-inbox--stop-watches)))))


(ert-deftest assistant-inbox-test-reply-clears-wait-you ()
  (assistant-inbox-test--with-copy
    (let ((dir (expand-file-name "20250102-design-review" root)))
      ;; Alex answers without any header: no longer waiting on him.
      (assistant-inbox-write-turn dir "Keep the header simple, and add a status label.\n" "alex")
      (let ((ch (assistant-inbox-read-thread dir)))
        (should (eq (plist-get ch :state) 'active))
        (should-not (assistant-inbox-waiting-on-you-p ch)))
      ;; Casey writes again without a header: back to waiting on Alex.
      (assistant-inbox-write-turn dir "Should the label show the date?\n" "casey")
      (should (eq (plist-get (assistant-inbox-read-thread dir) :state) 'wait-you))
      ;; Alex answers and names who is next.
      (assistant-inbox-write-turn dir "#+WAITING_ON: Morgan\n\nMorgan, decide.\n" "alex")
      (should (eq (plist-get (assistant-inbox-read-thread dir) :state) 'active))
      ;; An explicit DONE still wins until someone writes after it.
      (assistant-inbox-write-turn dir "#+STATE: DONE\n" "alex" t)
      (should (eq (plist-get (assistant-inbox-read-thread dir) :state) 'done)))))

(ert-deftest assistant-inbox-test-keywords-only-at-top ()
  (should (equal (cdr (assoc "STATE" (assistant-inbox--keywords "#+STATE: DONE\n\nbody\n#+STATE: ACTIVE\n")))
                 "DONE"))
  (should-not (assoc "STATE" (assistant-inbox--keywords "body\n#+STATE: DONE\n"))))


(require 'assistant-inbox-lint)

(ert-deftest assistant-inbox-test-lint-valid-and-invalid ()
  (assistant-inbox-test--with-copy
    (should-not (assistant-inbox-lint-root root))
    (let* ((dir (assistant-inbox-new-thread))
           (id (file-name-nondirectory (directory-file-name dir))))
      (insert "Body of first message.")
      (assistant-inbox-post-reply)
      (assistant-inbox-set-title "Valid alias")
      (should-not (assistant-inbox-lint-root root))
      ;; A malformed timestamp, missing status metadata, dangling alias,
      ;; malformed filename and duplicate metadata must be detected.
      (with-temp-file (expand-file-name "20260230-120000.alex.org" dir)
        (insert "A turn.\n"))
      (with-temp-file (expand-file-name "20261228-120000.alex.status.org" dir)
        (insert "#+AUTHOR: Alex\n"))
      (with-temp-file (expand-file-name "bad-turn.org" dir)
        (insert "A turn.\n"))
      (with-temp-file (expand-file-name "20261228-120001.alex.org" dir)
        (insert "#+STATE: DONE\n#+STATE: ACTIVE\n\nBody.\n"))
      (make-symbolic-link "missing" (expand-file-name "broken" root))
      (let ((errors (string-join (assistant-inbox-lint-root root) "\n")))
        (dolist (error '("invalid timestamp"
                         "status turn requires STATE"
                         "invalid turn filename"
                         "duplicate STATE"
                         "alias must point directly"))
          (should (string-match-p error errors)))
        (should (string-match-p id errors))))))

(declare-function evil-mode "evil")
(declare-function evil-normal-state "evil-states")
(declare-function evil-insert-state "evil-states")

(ert-deftest assistant-inbox-test-evil-mouse-navigation ()
  (skip-unless (require 'evil nil t))
  (unwind-protect
      (progn
        (evil-mode 1)
        (assistant-inbox-test--check-mouse-navigation))
    (evil-mode -1)))

(ert-deftest assistant-inbox-test-evil-bindings ()
  (skip-unless (require 'evil nil t))
  (unwind-protect
      (progn
        (evil-mode 1)
        (with-temp-buffer
          (assistant-inbox-mode)
          (evil-normal-state)
          (should (eq (key-binding (kbd "N")) #'assistant-inbox-new-thread))
          (should (eq (key-binding (kbd "r")) #'assistant-inbox-reply)))
        (with-temp-buffer
          (assistant-inbox-thread-mode)
          (assistant-inbox--install-thread-map)
          (evil-normal-state)
          (should (eq (key-binding (kbd "n")) #'assistant-inbox-next-turn))
          (should (eq (key-binding (kbd "TAB")) #'org-cycle)))
        (with-temp-buffer
          (assistant-inbox-reply-mode)
          (evil-insert-state)
          (should (eq (key-binding (kbd "C-c C-c")) #'assistant-inbox-post-reply))
          (should (eq (key-binding (kbd "C-c C-w")) #'assistant-inbox-set-waiting-on))))
    (evil-mode -1)))

(provide 'assistant-inbox-test)
;;; assistant-inbox-test.el ends here
