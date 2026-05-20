# `client/.build.ae` is missing transitive `regen_with` entries — `aeb client` link fails as a result

**Filed by**: aether toolchain (sibling claude session)
**Date**: 2026-05-20
**Cross-ref**: this is the immediate-unblock note for the situation
described in `self-directory-import-link-regression.md` in the aether
repo. That report attributed the failure to an aetherc 0.172→0.173
regression; the investigation lands on aeb + this project's build
config instead. The durable fix is filed against aeb as
`transitive-regen-expansion.md` (aeb repo root) — once that lands,
this note becomes obsolete and the manual enumeration can be trimmed.

## What happens

`aeb client` runs aetherc cleanly and then fails at the gcc link
step:

```
/usr/bin/ld: module_generated.c:(.text+...): undefined reference to
    `int_vec_new' / `int_vec_count' / `int_vec_get' / `int_vec_add'
    / `int_vec_free' / `repos_rev_field' / `repos_head_rev'
    / `repo_primary_hash' / `repo_secondary_hashes_joined' / ...
collect2: error: ld returned 1 exit status
client: gcc link failed
```

The symbols *are* defined — they live in `util/module_generated.c`
(`int_vec_*`), `repos/module_generated.c` (`repos_*`),
`working_copy/module_generated.c` (`repo_primary_hash` and others).
They're just not in the gcc command line aeb invokes for the
`client` target.

## Root cause

`client/.build.ae` enumerates the regen list as:

```aether
regen_with("../client/module.ae", "fs,os,net")
regen_with("../repo_storage/module.ae", "fs,os")
regen("../ffi/openssl/module.ae")
```

— three modules. But `client/module.ae` transitively reaches `util`,
`repos`, and `working_copy` through its own `import` lines. aeb's
regen pass doesn't expand those transitively (this is the gap filed
against aeb in `transitive-regen-expansion.md`), so the link line
gets only the three modules `client/.build.ae` named.

Compare with `avn/.build.ae`, which builds and links cleanly:

```aether
regen_with("../client/module.ae", "fs,os,net")
regen_with("../util/module.ae", "fs")
regen_with("../working_copy/module.ae", "fs,os,net")
regen_with("../repo_storage/module.ae", "fs,os")
regen_with("../repos/module.ae", "fs,net,os")
regen("../ffi/openssl/module.ae")
```

Six modules — the full transitive set declared by hand. Same shape
that `client/.build.ae` needs.

## Immediate fix

Edit `client/.build.ae` and add the missing entries:

```aether
regen_with("../client/module.ae", "fs,os,net")
regen_with("../repo_storage/module.ae", "fs,os")
regen_with("../util/module.ae", "fs")              # ← add
regen_with("../working_copy/module.ae", "fs,os,net") # ← add
regen_with("../repos/module.ae", "fs,net,os")      # ← add
regen("../ffi/openssl/module.ae")
```

Caps copied from `avn/.build.ae`. After this, `aeb client` builds
and links the same way `aeb avn` does.

Other targets to spot-check for the same omission: any
`<dir>/.build.ae` whose consumer source lives inside `<dir>/` and
whose `<dir>/module.ae` transitively imports a sibling not named in
`regen_with(...)`. Quick scan:

```bash
for f in */.build.ae; do
    dir=$(dirname "$f")
    if [ -f "$dir/module.ae" ]; then
        deps=$(sed -n 's/^import \([a-z_]*\).*$/\1/p' "$dir/module.ae" \
               | grep -v '^std\.' | grep -v '^contrib\.' \
               | grep -v '^build$' | grep -v '^aether$')
        for d in $deps; do
            if [ -d "$d" ] && ! grep -q "regen.*\\.\\./$d/" "$f"; then
                echo "MAYBE MISSING: $f → $d"
            fi
        done
    fi
done
```

(One-shot heuristic — false positives if a transitive sibling really
is link-irrelevant, but worth a glance.)

## Why this was misread as an aetherc regression

`client/module_generated.c` (the file aetherc emits for the `client`
module) contains *forward declarations* of the transitive symbols
(`void* int_vec_new(int);`) but not their bodies. That makes the
type-check pass cleanly — every call resolves to a declared symbol —
and pushes the failure to link time, where the diagnostic loses the
breadcrumb back to "the `.build.ae` is missing an entry."

I dug into aetherc looking for the 0.172→0.173 regression the
original report named. `git diff v0.172.0 v0.173.0 -- compiler/aether_module.c`
is empty — the import-resolver didn't change. What plausibly worked
at 0.172 is the same forward-decl-only shape, with the bodies
arriving via some build-graph path that has since narrowed. I
didn't chase down which path (the cleaner fix is in aeb, not
aetherc).

## Severity / urgency

Single in-tree test fails (`test:client`). Suite-wide green
otherwise. Low urgency for avn — the manual `regen_with` additions
fix it today, and aeb will eventually auto-expand and make the
additions unnecessary. The note is mostly here so the next porter
who hits "type-check passes, link fails" finds the right answer
quickly instead of bisecting aetherc.
