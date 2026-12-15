## What and why

<!-- One paragraph. Link the issue: Closes #123 -->

## Production impact

<!-- What merging does, via .github/workflows/deploy.yml: -->
- Platform resources changed:
- App resources changed:
- DSpace image versions changed: yes / no
- Anything destroyed or replaced:

## Verification

- [ ] `scripts/check.sh` passes
- [ ] `terraform-plan` summary reviewed (if `envs/` or `modules/` changed)
- [ ] README updated if behaviour changed
