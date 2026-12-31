# Run strict byte compilation, tests and format checks without extra packages.
test:
    emacs --batch -Q -L . --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile assistant-inbox.el assistant-inbox-lint.el
    emacs --batch -Q -L . -l assistant-inbox -l assistant-inbox-test.el -f ert-run-tests-batch-and-exit
    emacs --batch -Q -L . -l assistant-inbox-lint --eval '(assistant-inbox-lint-batch "test-fixtures")'
    emacs --batch -Q -L . -l assistant-inbox-lint --eval '(assistant-inbox-lint-batch "sample-threads")'

# Save a polished screenshot to screenshots/assistant-inbox-polished.png.
# Uses a temporary copy of sample-threads so no private inbox is read.
# Shows the inbox on top and the thread below in one frame, with the
# Smart Keymap thread open.
# On Cairo builds exports with x-export-frames (returns image data);
# on macOS NS falls back to `screencapture -l<CGWindowID>` via
# screenshots/window-id.swift.
# Requires a GUI Emacs; pass an absolute OUT if you want another file.
screenshot OUT="screenshots/assistant-inbox-polished.png":
    #!/usr/bin/env bash
    set -euo pipefail
    REPO="$(pwd -P)"
    TMPDIR="$(mktemp -d "${TMPDIR:-/tmp}/assistant-inbox-screenshot-XXXXXX")"
    trap 'rm -rf "$TMPDIR"' EXIT
    cp -R "$REPO/sample-threads" "$TMPDIR/inbox"
    ABS_OUT="$(python3 -c 'import os,sys; print(os.path.abspath(sys.argv[1]))' "{{OUT}}")"
    mkdir -p "$(dirname "$ABS_OUT")"
    echo "Capturing to $ABS_OUT from $TMPDIR/inbox (repo $REPO)"
    # Absolute -L and absolute load path keep default-directory (~) harmless on NS.
    emacs -Q --geometry 150x60 -L "$REPO" -l "$REPO/screenshots/screenshot.el" \
        --eval "(assistant-inbox-screenshot \"$TMPDIR/inbox\" \"$ABS_OUT\")"
    ls -lh "$ABS_OUT"
