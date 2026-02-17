import std/[os, osproc, strutils, tempfiles, strtabs, sequtils, re]

var pass = 0
var fail = 0

let rl = absolutePath("rl")
let (dbFile, dbPath) = createTempFile("rl_test_", ".db")
dbFile.close()
removeFile(dbPath)  # let rl create it fresh

template check(label: string, output: string, expected: string) =
  if expected in output:
    echo "  ✓ ", label
    inc pass
  else:
    echo "  ✗ ", label
    echo "    expected to find: ", expected
    echo "    got: ", output
    inc fail

template checkNot(label: string, output: string, unexpected: string) =
  if unexpected notin output:
    echo "  ✓ ", label
    inc pass
  else:
    echo "  ✗ ", label
    echo "    expected NOT to find: ", unexpected
    echo "    got: ", output
    inc fail

proc run(args: varargs[string]): string =
  let cmd = @[rl] & @args
  let (output, _) = execCmdEx(cmd.join(" "), env = newStringTable({"RL_DB": dbPath}))
  output

proc stripAnsi(s: string): string =
  ## Strip ANSI escape codes
  s.replace(re"\x1b\[[0-9;]*m", "")

echo "=== rl integration tests ==="
echo ""

# --- help ---
echo "help:"
check "shows usage", run("help"), "tiny reading list manager"
check "no args shows help", run(), "tiny reading list manager"

# --- add + list ---
echo "add + list:"
check "add confirms", run("add", "https://example.com/one", "First Item"), "Added: First Item"
check "add second", run("add", "https://example.com/two", "Second Item"), "Added: Second Item"

var res = run("ls")
check "list shows first", res, "First Item"
check "list shows second", res, "Second Item"
check "list shows count", res, "2 items"

# --- add with auto-title ---
echo "add auto-title:"
check "fetches or falls back", run("add", "https://example.com"), "Added:"

# --- done ---
echo "done:"
# item [1] is most recent (sort desc) — that's the example.com we just added
check "done confirms", run("done", "1"), "Marked as read"

res = run("ls")
check "list has 2 after done", res, "2 items"

# --- list -a shows done ---
echo "list -a:"
res = run("ls", "-a")
check "shows all count", res, "3 all items"
check "done item has check", res, "✓"

# --- top + bot ---
echo "top + bot:"
discard run("add", "https://example.com/three", "Third Item")

# Parse list into ordered titles by stripping ANSI and finding [N] lines
proc getTitles(): seq[string] =
  let raw = run("ls").stripAnsi()
  result = @[]
  for line in raw.splitLines():
    if line.strip().startsWith("["):
      # Line like "  [1] Third Item" — grab everything after "] "
      let idx = line.find("] ")
      if idx >= 0:
        result.add(line[idx + 2 .. ^1].strip())

# Force a known order: top Third, then top First
# top pushes to [1], so last one topped = [1]
var titles = getTitles()
for i, t in titles:
  if "First" in t:
    discard run("top", $(i + 1))
    break
titles = getTitles()
for i, t in titles:
  if "Third" in t:
    discard run("top", $(i + 1))
    break

titles = getTitles()
check "setup: Third at top", titles[0], "Third"

# bot [1]: Third should move to last
res = run("bot", "1")
check "bot confirms", res, "Moved to bottom: Third Item"
titles = getTitles()
check "bot: Third at bottom", titles[^1], "Third"
check "bot: Third not at top", $("Third" in titles[0]), "false"

# top [last]: Third should move back to first
res = run("top", $titles.len)
check "top confirms", res, "Moved to top: Third Item"
titles = getTitles()
check "top: Third at top", titles[0], "Third"

# --- rm single ---
echo "rm:"
res = run("rm", "3")
check "rm confirms", res, "Removed"

res = run("ls")
check "list has 2 after rm", res, "2 items"

# --- rm range ---
echo "rm range:"
discard run("add", "https://example.com/x", "X")
discard run("add", "https://example.com/y", "Y")
discard run("add", "https://example.com/z", "Z")

res = run("rm", "1-3")
check "rm range removes multiple", res, "Removed:"
check "rm range count", $(res.count("Removed:")), "3"

# --- rm with -a ---
echo "rm -a:"
discard run("rm", "1-99", "-a")
res = run("ls", "-a")
check "rm -a clears everything", res, "empty"

# --- bad inputs ---
echo "bad inputs:"
check "rm bad index", run("rm", "999"), "No items"
check "done bad index", run("done", "999"), "No item"
check "open bad index", run("open", "999"), "No item"
check "top bad index", run("top", "999"), "No item"
check "bot bad index", run("bot", "999"), "No item"
check "unknown command", run("nope"), "Unknown command"

# --- cleanup ---
removeFile(dbPath)

echo ""
echo "=== ", pass, " passed, ", fail, " failed ==="
if fail > 0:
  quit(1)
