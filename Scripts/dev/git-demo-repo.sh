#!/bin/sh
# Scripts/dev/git-demo-repo.sh <dir>: a scratch repository for -selfTest git (technical-design.md §19): an invented identity, nothing of the author's git
# configuration; branches, a merge, a tag, and every kind of change in the work tree.
set -e
R=$1; rm -rf "$R"; mkdir -p "$R/src" "$R/docs"; cd "$R"
g() { when=$1; shift; HOME=/nonexistent GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_DATE="$when" GIT_COMMITTER_DATE="$when" \
  /usr/bin/git -c user.name=demo -c user.email=demo@example.com -c commit.gpgsign=false "$@"; }
now=$(date +%s)
g "$((now-86400*9))" init -q -b main
printf 'print("shop")\n' > app.py; printf '# shop\n' > README.md; printf 'def util():\n    return 1\n' > src/util.py
printf 'a file that will be renamed, long enough to be recognised\n' > old.txt; printf 'guide\n' > docs/guide.md
# Names too long for the panel: they must be cut short, never wrapped into the next row.
mkdir -p docs/guides/getting-started; printf 'install\n' > docs/guides/getting-started/installation-and-first-run-on-macos.md
g "$((now-86400*9))" add -A; g "$((now-86400*9))" commit -q -m "Storefront skeleton"
g "$((now-86400*7))" checkout -q -b feature/cart
printf 'def cart():\n    return []\n' > src/cart.py; g "$((now-86400*7))" add -A; g "$((now-86400*7))" commit -q -m "Add the cart"
printf 'def cart():\n    return [1]\n' > src/cart.py; g "$((now-86400*6))" commit -q -am "Cart holds items"
g "$((now-86400*5))" checkout -q main
printf '# shop\n\nStorefront.\n' > README.md; g "$((now-86400*5))" commit -q -am "Describe the project"
g "$((now-86400*4))" checkout -q -b fix/login
printf 'login\n' > src/login.py; g "$((now-86400*4))" add -A; g "$((now-86400*4))" commit -q -m "Fix the login redirect"
g "$((now-86400*3))" checkout -q main
g "$((now-86400*3))" merge -q --no-ff -m "Merge feature/cart" feature/cart
g "$((now-86400*3))" tag v1.0
printf 'print("shop 2")\n' > app.py; g "$((now-86400*2))" commit -q -am "Bump the banner"
g "$((now-3600*5))" checkout -q -b feature/search
printf 'search\n' > src/search.py; g "$((now-3600*5))" add -A; g "$((now-3600*5))" commit -q -m "Search by name"
g "$((now-3600*2))" checkout -q main
printf 'guide v2\n' > docs/guide.md
g "$((now-3600*2))" commit -q -am "Update the guide so that new contributors can set the project up without asking anyone" -m "The old guide assumed a database was already running.

- list the services to start first
- say which port each one listens on"
# Two branches newer than what is checked out, for lines that cross: one off an older commit of
# main, and main merged into fix/login.
g "$((now-60*90))" checkout -q fix/login
g "$((now-60*90))" merge -q --no-ff -m "Merge main into fix/login" main
g "$((now-3600))" checkout -q -b wip/banner main~1
printf 'print("shop, taller")\n' > app.py; g "$((now-3600))" commit -q -am "尝试把首页的横幅加高一些，同时调整标题的字号和行距，让小屏幕上也能完整显示出来"
g "$now" checkout -q main
g "$now" branch backup/main-before-the-big-refactor
g "$now" tag v1.1.0-beta.2
# The work tree: modified, staged new, untracked, renamed, an untracked folder.
printf 'print("shop 3")\n' > app.py
printf 'staged\n' > staged.txt; g "$now" add staged.txt
printf 'notes\n' > notes.txt
g "$now" mv old.txt moved.txt
printf 'def util():\n    return 2\n' > src/util.py
mkdir scratch; printf 'x\n' > scratch/tmp.txt
printf 'install, again\n' > docs/guides/getting-started/installation-and-first-run-on-macos.md
