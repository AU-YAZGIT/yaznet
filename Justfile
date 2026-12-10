# Developer shortcuts. The real logic is in tests/run_all.sh.
# Arguments go straight through:  just test -v verdicts

default:
    @just --list

# run all tests (optional: -v, and name filters like "verdicts")
test *args:
    @bash tests/run_all.sh {{args}}

# bash -n on every script, plus shellcheck if it is installed
lint *args:
    @bash tests/run_all.sh --lint {{args}}

# lint, then tests (run before committing)
check *args:
    @bash tests/run_all.sh --all {{args}}

# render the terminal output with fake data, colour on
demo:
    @bash scripts/output.sh --demo --color
