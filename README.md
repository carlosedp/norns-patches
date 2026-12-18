# norns-patches

Local patches to norns core (`~/norns`), kept applied across norns updates. A norns update replaces
`~/norns` outright, so the patches live in this repo and are reapplied at every boot.

| patch            | what it does                                                                  | restart |
| ---------------- | ----------------------------------------------------------------------------- | ------- |
| `menu-mods-home` | MODS on the HOME menu; each panel remembers its last page (vehka's commit)    | matron  |
| `crone-memsize`  | scsynth gets 64 MB of real-time memory instead of 8 MB                        | sclang  |

Each patch is exported from a branch of the same name in a norns checkout (`../norns`), cut from the
release tag the norns runs (now `v2.9.4`).

## On the norns

```bash
git clone <this repo> ~/norns-patches
~/norns-patches/norns-patches.sh -L install-service   # apply at every boot, before norns starts
~/norns-patches/norns-patches.sh -L status
```

The boot service (`norns-patches.service`, pulled in by `norns.target`) applies missing patches before
matron and sclang start, so no restart is needed. A patch that no longer applies is skipped and norns
boots stock: `journalctl -u norns-patches` shows it. The unit is in `/etc`, which updates leave alone.

## From another machine (ssh)

```bash
./norns-patches.sh status                # -H user@host, default we@norns.local
./norns-patches.sh apply [name...]       # -n dry run, -r restart norns after
./norns-patches.sh revert [name...]
```

## After a norns update

`status` shows `CONFLICT` for a patch whose files changed. In the norns checkout, rebase its branch
onto the new tag, then:

```bash
./norns-patches.sh export                # patches/*.patch from the branches in patches.txt
git commit -am "Rebase patches on vX.Y.Z" && git push
```

On the norns: `git -C ~/norns-patches pull`, then reboot (or `-L apply` and SYSTEM > RESTART).

## Adding a patch

Make a branch in the norns checkout from the release tag, add `name branch restart` to `patches.txt`,
run `export` and commit.
