# Run strict byte compilation, tests and format checks without extra packages.
test:
    emacs --batch -Q -L . --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile assistant-inbox.el assistant-inbox-lint.el
    emacs --batch -Q -L . -l assistant-inbox -l assistant-inbox-test.el -f ert-run-tests-batch-and-exit
    emacs --batch -Q -L . -l assistant-inbox-lint --eval '(assistant-inbox-lint-batch "test-fixtures")'
    emacs --batch -Q -L . -l assistant-inbox-lint --eval '(assistant-inbox-lint-batch "sample-threads")'
