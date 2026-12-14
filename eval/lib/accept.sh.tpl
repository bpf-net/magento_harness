# Acceptance: the hidden tests of this task (hidden/tests.txt, from the real fix) must pass.
# Run by eval/run.sh and eval/validate-task.sh from the project root.
. "$HARNESS/eval/lib/accept-lib.sh"
run_hidden_tests
