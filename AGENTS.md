# Contracts review guidance

This is a public Solidity repository. Follow `CLAUDE.md` for project conventions.
Review the current commit for correctness and security separately. Use synthetic
accounts and fixtures. Never sign, broadcast, deploy or merge during review.
Keep credentials, traces and sensitive findings out of PRs, issues, logs and
artifacts. Use the private reporting route in `SECURITY.md`.

## Code Review Rules

- Require authorization at the contract boundary for every role, custody and
  asset state change. Test allowed and denied transitions, replay rejection,
  and preservation of ownership and balances on failure.
- Require storage layout compatibility and initialization tests for proxy
  upgrades. Escalate changes to upgrade authority, custody or signing policy
  for independent human review.
- For ABI or event changes, compare signatures and indexed fields with the
  previous release. Verify SDK, indexer and service compatibility with fixtures
  or document the coordinated migration before approval.

## Validation

Use the CI Foundry version with recursive submodules. Run `forge fmt --check`,
`forge build`, `forge test --fuzz-runs 10000` and
`forge test --match-contract STRIDEAttackVectors`. For size checks run
`FOUNDRY_PROFILE=deploy forge build --sizes`. Preserve the existing invariant,
coverage, gas, fork and analysis checks. Report any checks that could not run
and repeat both review passes after fixes.
