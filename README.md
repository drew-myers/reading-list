# rl

A tiny reading list manager. CLI, SQLite, syncs to Apple Notes.

## Install

Requires [Nim](https://nim-lang.org/) and [Just](https://github.com/casey/just).

```
just install
```

## Usage

```
rl add <url> [title]    # add a URL (auto-fetches title)
rl ls                   # show reading list
rl ls -a                # include done items
rl open <id>            # open in browser
rl done <id>            # mark as read
rl rm <id|range> [-a]   # remove (e.g. rl rm 3 or rl rm 1-5)
rl top <id>             # move to top
rl bot <id>             # move to bottom
rl sync                 # sync to Apple Notes
```

## Data

SQLite database lives at `~/.local/share/reading-list/reading_list.db`.
