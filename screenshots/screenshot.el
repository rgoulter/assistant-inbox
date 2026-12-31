;;; screenshot.el --- Reproducible screenshot for assistant-inbox -*- lexical-binding: t; -*-

(require 'assistant-inbox)

(defconst assistant-inbox-screenshot--directory
  (file-name-directory (or load-file-name buffer-file-name))
  "Directory containing the screenshot support files.")

(defvar assistant-inbox-screenshot--frame-width 1500
  "Target frame pixel width.")
(defvar assistant-inbox-screenshot--frame-height 1050
  "Target frame pixel height.")

(defun assistant-inbox-screenshot--add-package-dirs ()
  "Add directories from ASSISTANT_INBOX_SCREENSHOT_PACKAGES to `load-path'."
  (let ((env (getenv "ASSISTANT_INBOX_SCREENSHOT_PACKAGES")))
    (when (and env (not (string-empty-p env)))
      (dolist (dir (split-string env ":" t " *"))
        (let ((d (expand-file-name dir)))
          (when (file-directory-p d)
            (add-to-list 'load-path d)))))))

(assistant-inbox-screenshot--add-package-dirs)

(defun assistant-inbox-screenshot--macos-window-id (title)
  "Return the CoreGraphics window number for frame TITLE, or nil.
On macOS NS the frame parameter `window-id' is not the CGWindowID,
so this looks it up via a Swift helper that checks the window owner
PID.  The helper is expected at `window-id.swift' next to this file."
  (when (eq system-type 'darwin)
    (let* ((helper (expand-file-name "window-id.swift"
                                     assistant-inbox-screenshot--directory))
           (pid (number-to-string (emacs-pid)))
           (out (when (file-readable-p helper)
                  (with-temp-buffer
                    (let ((status (call-process "swift" nil t nil helper title pid)))
                      (when (zerop status)
                        (string-trim (buffer-string))))))))
      (when (and out (string-match-p "\\`[0-9]+\\'" out))
        (string-to-number out)))))

(defun assistant-inbox-screenshot--export-frame (path)
  "Save the selected frame to PATH as PNG.
Prefer `x-export-frames' (Cairo); on macOS NS fall back to
`screencapture -x -o -l<windowid>'."
  (cond
   ((fboundp 'x-export-frames)
    (message nil)
    (redisplay t)
    (let ((data (x-export-frames nil 'png)))
      (unless data
        (error "x-export-frames returned nil"))
      (let ((coding-system-for-write 'binary))
        (with-temp-file path
          (set-buffer-multibyte nil)
          (insert data)))
      (message nil)))
   ((eq system-type 'darwin)
    (message nil)
    (let ((wid (assistant-inbox-screenshot--macos-window-id
                (or (frame-parameter nil 'name) "Assistant Inbox"))))
      (unless wid
        (error "CGWindowID lookup failed for pid %d (Screen Recording permission?)" (emacs-pid)))
      (redisplay t)
      (let ((status (call-process "screencapture" nil nil nil
                                  "-x" "-o" (format "-l%d" wid) path)))
        (unless (zerop status)
          (error "screencapture -l failed with status %d" status))
        (message nil))))
   (t
    (error "No frame export available on this build (no x-export-frames and not macOS)"))))

(defun assistant-inbox-screenshot--setup-frame ()
  "Configure the selected frame for screenshots."
  (when (fboundp 'tool-bar-mode) (ignore-errors (tool-bar-mode -1)))
  (when (fboundp 'scroll-bar-mode) (ignore-errors (scroll-bar-mode -1)))
  (when (fboundp 'horizontal-scroll-bar-mode) (ignore-errors (horizontal-scroll-bar-mode -1)))
  (ignore-errors (menu-bar-mode -1))
  (setq-default cursor-type 'box)
  (setq cursor-in-non-selected-windows nil)
  (ignore-errors (load-theme 'modus-operandi t))
  (when (display-graphic-p)
    (ignore-errors
      (set-face-attribute 'default nil :background "#fef9ec" :foreground "#2e2e2e")
      (set-face-attribute 'fringe nil :background "#fef9ec")
      (set-face-attribute 'header-line nil :background "#fef9ec" :foreground "#5a6675")
      (set-face-attribute 'mode-line nil :background "#f2e9d9" :foreground "#5a4a3a" :box nil)
      (set-face-attribute 'mode-line-inactive nil :background "#f2e9d9" :foreground "#8a7a6a" :box nil)))
  (setq-default mode-line-format nil)
  (let ((candidates '("SF Mono-12" "Menlo-12" "JetBrains Mono-12" "DejaVu Sans Mono-12")))
    (catch 'done
      (dolist (font candidates)
        (when (ignore-errors (set-frame-font font nil t) t)
          (throw 'done t)))))
  (ignore-errors (set-frame-size nil
                                 assistant-inbox-screenshot--frame-width
                                 assistant-inbox-screenshot--frame-height
                                 t))
  (ignore-errors (set-frame-position nil 40 40))
  (setq frame-title-format "Assistant Inbox")
  (set-frame-name "Assistant Inbox")
  (when (display-graphic-p)
    (ignore-errors (set-frame-parameter nil 'internal-border-width 10))
    (ignore-errors (fringe-mode 8))
    (setq-default left-margin-width 1
                  right-margin-width 1
                  fringes-outside-margins t))
  (unless (require 'org-modern nil t)
    (error "Screenshot requires org-modern on the load path")))

(defun assistant-inbox-screenshot--short-header ()
  "Replace the inbox header with a short status count line."
  (let* ((root assistant-inbox--root)
         (threads (assistant-inbox-threads root))
         (shown (assistant-inbox-filter-threads threads assistant-inbox--filter root))
         (unread (seq-count (lambda (th) (assistant-inbox-thread-unread-p th root)) threads))
         (waiting (seq-count #'assistant-inbox-waiting-on-you-p threads)))
    (setq header-line-format
          (propertize (format " %d unread · %d waiting on you · filter: %s (%d/%d) "
                              unread waiting
                              (assistant-inbox--filter-label assistant-inbox--filter)
                              (length shown) (length threads))
                      'face 'assistant-inbox-meta))))

(defun assistant-inbox-screenshot--polish-inbox ()
  "Apply screenshot-only styling to the inbox buffer."
  (setq tabulated-list-padding 2)
  (setq-local tabulated-list-use-header-line nil)
  (tabulated-list-init-header)
  (assistant-inbox-refresh)
  (setq-local line-spacing 0.20)
  (setq-local left-margin-width 1)
  (setq-local right-margin-width 1)
  (setq-local fringes-outside-margins t)
  (when (display-graphic-p)
    (ignore-errors (set-window-fringes nil 8 6)))
  (hl-line-mode 1)
  (ignore-errors
    (face-remap-add-relative 'header-line '(:foreground "#5a6675" :weight semi-bold :height 0.95))
    (face-remap-add-relative 'hl-line :background "#f2e9d9"))
  (assistant-inbox-screenshot--short-header))

(defun assistant-inbox-screenshot--center-thread (win)
  "Centre the thread buffer in WIN to about 90 columns of text."
  (when (and win (window-live-p win) (display-graphic-p))
    (let* ((text-width 90)
           (total (window-total-width win))
           (margin (max 0 (/ (- total text-width) 2))))
      (set-window-margins win margin margin)
      (set-window-fringes win 8 6)
      (with-current-buffer (window-buffer win)
        (setq-local left-margin-width margin)
        (setq-local right-margin-width margin)
        (setq-local line-spacing 0.18)))))

(defun assistant-inbox-screenshot (inbox-dir out-path)
  "Open INBOX-DIR in a polished layout and save a PNG to OUT-PATH.
INBOX-DIR should be a temporary copy of `sample-threads'; OUT-PATH is
an absolute file name.  State is kept next to INBOX-DIR, never in the repo."
  (let* ((inbox-dir (expand-file-name inbox-dir))
         (out-path (expand-file-name out-path))
         (assistant-inbox-directory inbox-dir)
         (assistant-inbox-state-file (expand-file-name ".assistant-inbox-state.eld" inbox-dir))
         (assistant-inbox-user "Alex")
         (assistant-inbox-author-faces
          '(("Alex" . assistant-inbox-author-2)
            ("Morgan" . assistant-inbox-author-1)
            ("Casey" . assistant-inbox-author-3)))
         (assistant-inbox-auto-refresh nil))
    (condition-case err
        (progn
          (assistant-inbox-screenshot--setup-frame)
          (delete-other-windows)
          (assistant-inbox inbox-dir)
          (with-current-buffer "*Assistant Inbox*"
            (assistant-inbox-screenshot--polish-inbox)
            (setq mode-line-format nil))
          (let* ((thread-dir (expand-file-name "smart-keymap" inbox-dir))
                 (inbox-win (get-buffer-window "*Assistant Inbox*" t))
                 (inbox-buf (get-buffer "*Assistant Inbox*")))
            (unless (file-directory-p thread-dir)
              (let ((threads (assistant-inbox-threads inbox-dir)))
                (when threads
                  (setq thread-dir (plist-get (car threads) :dir)))))
            (when (and inbox-win thread-dir)
              (with-selected-window inbox-win
                (when (one-window-p)
                  (split-window-below))
                (let* ((thread-win (next-window inbox-win nil t))
                       (thread-buf (assistant-inbox-show-thread thread-dir inbox-dir)))
                  (unless (buffer-live-p thread-buf)
                    (error "No thread buffer for %s" thread-dir))
                  (set-window-buffer inbox-win inbox-buf)
                  (set-window-buffer thread-win thread-buf)
                  (with-selected-window thread-win
                    (goto-char (point-min))
                    (set-window-start thread-win (point-min)))
                  (with-current-buffer inbox-buf
                    (assistant-inbox-refresh)
                    (assistant-inbox-screenshot--short-header)
                    (setq mode-line-format nil))
                  (with-current-buffer thread-buf
                    (setq mode-line-format nil)
                    (setq-local cursor-type nil)
                    (setq-local cursor-in-non-selected-windows nil)
                    (ignore-errors
                      (face-remap-add-relative 'assistant-inbox-banner :background "#fef3d6")
                      (face-remap-add-relative 'assistant-inbox-turn-header :background "#f7efe2")
                      (face-remap-add-relative 'default :background "#fef9ec")))
                  (with-selected-window inbox-win
                    (fit-window-to-buffer nil 10 7))
                  (select-window inbox-win)
                  (with-current-buffer inbox-buf
                    (let* ((canon (assistant-inbox--canonical-dir thread-dir))
                           (canon-id (file-name-nondirectory (directory-file-name canon))))
                      (goto-char (point-min))
                      (let ((found nil))
                        (dolist (entry tabulated-list-entries)
                          (let* ((th (car entry))
                                 (th-dir (ignore-errors (assistant-inbox--canonical-dir (plist-get th :dir))))
                                 (th-id (plist-get th :id)))
                            (when (or (and th-dir (equal th-dir canon))
                                      (and th-id (equal th-id canon-id)))
                              (setq found th))))
                        (when found
                          (goto-char (point-min))
                          (while (and (not (eobp))
                                      (let ((cur (tabulated-list-get-id)))
                                        (not (and cur
                                                  (let ((cur-dir (ignore-errors (assistant-inbox--canonical-dir (plist-get cur :dir))))
                                                        (cur-id (plist-get cur :id)))
                                                    (or (and cur-dir (equal cur-dir canon))
                                                        (and cur-id (equal cur-id canon-id))))))))
                            (forward-line 1))
                          (unless (eobp)
                            (beginning-of-line)
                            (setq-local cursor-type nil)
                            (hl-line-highlight))))))))))
          (message nil)
          (redisplay t)
          (sleep-for 0.1)
          (redisplay t)
          ;; Apply final layout after a redisplay so margins stick.
          (let* ((inbox-win (get-buffer-window "*Assistant Inbox*" t))
                 (thread-buf (seq-find (lambda (b)
                                         (with-current-buffer b
                                           (derived-mode-p 'assistant-inbox-thread-mode)))
                                       (buffer-list)))
                 (thread-win (and thread-buf (get-buffer-window thread-buf t))))
            (when (and inbox-win (window-live-p inbox-win))
              (with-selected-window inbox-win
                (fit-window-to-buffer nil 10 7)))
            (when (and thread-win (window-live-p thread-win) (display-graphic-p))
              (assistant-inbox-screenshot--center-thread thread-win)
              (with-current-buffer (window-buffer thread-win)
                (setq-local cursor-type nil)
                (setq-local cursor-in-non-selected-windows nil))))
          (redisplay t)
          (sleep-for 0.6)
          (redisplay t)
          (message nil)
          (assistant-inbox-screenshot--export-frame out-path)
          (message nil)
          (kill-emacs 0))
      (error
       (princ (format "Screenshot failed: %s\n" (error-message-string err))
              'external-debugging-output)
       (kill-emacs 1)))))

(provide 'screenshot)
;;; screenshot.el ends here
