import std/[os, strutils, strformat, times, browsers, terminal, httpclient, re, envvars, osproc]
import db_connector/db_sqlite

const DbName = "reading_list.db"

proc getDbPath(): string =
  ## Use RL_DB env var if set, otherwise ~/.local/share/reading-list/
  let override = getEnv("RL_DB")
  if override != "":
    return override
  let dir = getHomeDir() / ".local" / "share" / "reading-list"
  createDir(dir)
  dir / DbName

proc initDb(db: DbConn) =
  db.exec(sql"""
    CREATE TABLE IF NOT EXISTS items (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      url TEXT NOT NULL,
      title TEXT,
      added_at TEXT NOT NULL,
      read_at TEXT,
      sort_at TEXT
    )
  """)


proc fetchTitle(url: string): string =
  ## Try to extract the <title> from a URL
  try:
    let client = newHttpClient(timeout = 5000)
    client.headers = newHttpHeaders({"User-Agent": "rl/0.1"})
    let body = client.getContent(url)
    var matches: array[1, string]
    if body.find(re"(?i)<title[^>]*>\s*(.*?)\s*</title>", matches) >= 0:
      result = matches[0].strip()
      # Clean up common suffixes and HTML entities
      result = result.replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">").replace("&#39;", "'").replace("&quot;", "\"")
    else:
      result = ""
  except:
    result = ""

proc add(db: DbConn, url: string, title: string = "") =
  let now = now().format("yyyy-MM-dd HH:mm:ss")
  var displayTitle = title
  if displayTitle == "":
    echo fmt"⏳ Fetching title for {url}..."
    displayTitle = fetchTitle(url)
    if displayTitle == "":
      displayTitle = url
  # New items go to the bottom of the list (1 second before current min sort_at)
  let minSort = db.getValue(sql"SELECT MIN(sort_at) FROM items WHERE read_at IS NULL")
  let sortAt = if minSort == "":
    now
  else:
    (parse(minSort, "yyyy-MM-dd HH:mm:ss") - initDuration(seconds = 1)).format("yyyy-MM-dd HH:mm:ss")
  db.exec(sql"INSERT INTO items (url, title, added_at, sort_at) VALUES (?, ?, ?, ?)",
          url, displayTitle, now, sortAt)
  echo fmt"✓ Added: {displayTitle}"

proc getActiveRows(db: DbConn): seq[Row] =
  db.getAllRows(sql"""
    SELECT id, url, title, added_at FROM items
    WHERE read_at IS NULL
    ORDER BY sort_at DESC
  """)

proc getAllRows(db: DbConn): seq[Row] =
  db.getAllRows(sql"""
    SELECT id, url, title, added_at FROM items
    ORDER BY sort_at DESC
  """)

proc resolveIndex(db: DbConn, indexStr: string, showAll: bool = false): Row =
  ## Convert a 1-based display index to the actual db row
  let rows = if showAll: db.getAllRows() else: db.getActiveRows()
  try:
    let idx = parseInt(indexStr)
    if idx >= 1 and idx <= rows.len:
      return rows[idx - 1]
  except ValueError:
    discard
  return @["", "", "", ""]

proc parseRange(spec: string): (int, int) =
  ## Parse "3" into (3,3) or "4-10" into (4,10)
  let parts = spec.split('-')
  if parts.len == 2:
    try:
      return (parseInt(parts[0]), parseInt(parts[1]))
    except ValueError:
      discard
  try:
    let n = parseInt(spec)
    return (n, n)
  except ValueError:
    discard
  return (0, 0)

proc list(db: DbConn, showAll: bool = false) =
  let rows = if showAll:
    db.getAllRows(sql"""
      SELECT id, url, title, added_at, read_at FROM items
      ORDER BY sort_at DESC
    """)
  else:
    db.getAllRows(sql"""
      SELECT id, url, title, added_at, read_at FROM items
      WHERE read_at IS NULL
      ORDER BY sort_at DESC
    """)
  if rows.len == 0:
    echo "📚 Reading list is empty. Add something with: rl add <url>"
    return
  let label = if showAll: "all items" else: "items"
  echo fmt"📚 Reading list ({rows.len} {label}):"
  echo ""
  for i, row in rows:
    let num = i + 1
    let url = row[1]
    let title = row[2]
    let addedAt = row[3]
    let readAt = row[4]
    let isDone = readAt != ""
    let display = if title != url: fmt"{title}" else: ""
    if isDone:
      if display != "":
        styledEcho fgBlack, styleBright, fmt"  [{num}] ✓ {display}"
        styledEcho fgBlack, styleBright, fmt"      {url}"
      else:
        styledEcho fgBlack, styleBright, fmt"  [{num}] ✓ {url}"
      styledEcho fgBlack, styleBright, fmt"      done {readAt}", resetStyle
    else:
      if display != "":
        styledEcho fgCyan, fmt"  [{num}] ", resetStyle, styleBright, display
        echo fmt"      {url}"
      else:
        styledEcho fgCyan, fmt"  [{num}] ", resetStyle, url
      styledEcho fgBlack, styleBright, fmt"      added {addedAt}", resetStyle
    echo ""

proc open(db: DbConn, indexStr: string) =
  let row = db.resolveIndex(indexStr)
  if row[0] == "":
    echo fmt"✗ No item at index {indexStr}"
    return
  echo fmt"🌐 Opening: {row[2]}"
  openDefaultBrowser(row[1])

proc done(db: DbConn, indexStr: string) =
  let row = db.resolveIndex(indexStr)
  if row[0] == "":
    echo fmt"✗ No item at index {indexStr}"
    return
  let now = now().format("yyyy-MM-dd HH:mm:ss")
  db.exec(sql"UPDATE items SET read_at = ? WHERE id = ?", now, row[0])
  echo fmt"✓ Marked as read: {row[2]}"

proc rm(db: DbConn, spec: string, showAll: bool = false) =
  let (lo, hi) = parseRange(spec)
  if lo == 0:
    echo fmt"✗ Invalid index or range: {spec}"
    return
  let rows = if showAll: db.getAllRows() else: db.getActiveRows()
  var count = 0
  for i in lo..hi:
    if i >= 1 and i <= rows.len:
      let row = rows[i - 1]
      db.exec(sql"DELETE FROM items WHERE id = ?", row[0])
      echo fmt"🗑 Removed: {row[2]}"
      count += 1
  if count == 0:
    echo fmt"✗ No items in range {spec}"

proc top(db: DbConn, indexStr: string) =
  let row = db.resolveIndex(indexStr)
  if row[0] == "":
    echo fmt"✗ No item at index {indexStr}"
    return
  # Set sort_at to 1 second after the current highest
  let maxSort = db.getValue(sql"SELECT MAX(sort_at) FROM items WHERE read_at IS NULL")
  let newSort = (parse(maxSort, "yyyy-MM-dd HH:mm:ss") + initDuration(seconds = 1)).format("yyyy-MM-dd HH:mm:ss")
  db.exec(sql"UPDATE items SET sort_at = ? WHERE id = ?", newSort, row[0])
  echo fmt"⬆ Moved to top: {row[2]}"

proc bot(db: DbConn, indexStr: string) =
  let row = db.resolveIndex(indexStr)
  if row[0] == "":
    echo fmt"✗ No item at index {indexStr}"
    return
  # Set sort_at to 1 second before the current lowest
  let minSort = db.getValue(sql"SELECT MIN(sort_at) FROM items WHERE read_at IS NULL")
  let newSort = (parse(minSort, "yyyy-MM-dd HH:mm:ss") - initDuration(seconds = 1)).format("yyyy-MM-dd HH:mm:ss")
  db.exec(sql"UPDATE items SET sort_at = ? WHERE id = ?", newSort, row[0])
  echo fmt"⬇ Moved to bottom: {row[2]}"

const NoteName = "Reading List"
const RemindersListName = "Reading List"

proc escapeAppleScript(s: string): string =
  ## Escape a string for embedding in AppleScript
  s.replace("\\", "\\\\").replace("\"", "\\\"")

proc sync(db: DbConn) =
  let rows = db.getActiveRows()

  # Build HTML body
  var html = "<h1>📚 Reading List</h1>"
  if rows.len == 0:
    html &= "<p>Nothing to read! Add something with <b>rl add &lt;url&gt;</b></p>"
  else:
    html &= "<ul>"
    for row in rows:
      let url = row[1]
      let title = row[2]
      let addedAt = row[3]
      let display = if title != url: title else: url
      html &= fmt"<li><a href=""{url}"">{display.escapeAppleScript()}</a><br><small>{addedAt}</small></li>"
    html &= "</ul>"

  let escapedHtml = html.escapeAppleScript()
  let script = "tell application \"Notes\"\n" &
    "  set noteName to \"" & NoteName & "\"\n" &
    "  set noteFound to false\n" &
    "  repeat with n in notes of default account\n" &
    "    if name of n is noteName then\n" &
    "      set body of n to \"" & escapedHtml & "\"\n" &
    "      set noteFound to true\n" &
    "      exit repeat\n" &
    "    end if\n" &
    "  end repeat\n" &
    "  if not noteFound then\n" &
    "    make new note at default account with properties {name:noteName, body:\"" & escapedHtml & "\"}\n" &
    "  end if\n" &
    "end tell"

  let (output, exitCode) = execCmdEx("osascript -e " & quoteShell(script))
  if exitCode == 0:
    echo "📝 Synced " & $rows.len & " items to Apple Notes → \"" & NoteName & "\""
  else:
    echo "✗ Failed to sync to Apple Notes"
    echo output.strip()

proc pull(db: DbConn) =
  ## Pull URLs from Apple Reminders "Reading List" list
  # Fetch all uncompleted reminders, then mark them completed
  let fetchScript =
    "tell application \"Reminders\"\n" &
    "  try\n" &
    "    set rlList to list \"" & RemindersListName & "\"\n" &
    "  on error\n" &
    "    return \"NO_LIST\"\n" &
    "  end try\n" &
    "  set rems to (reminders of rlList whose completed is false)\n" &
    "  set ids to {}\n" &
    "  set output to \"\"\n" &
    "  repeat with r in rems\n" &
    "    set n to name of r\n" &
    "    set b to body of r\n" &
    "    set output to output & n & \"\\t\" & b & \"\\n\"\n" &
    "    set end of ids to id of r\n" &
    "  end repeat\n" &
    "  repeat with rid in ids\n" &
    "    set completed of (first reminder of rlList whose id is rid) to true\n" &
    "  end repeat\n" &
    "  return output\n" &
    "end tell"

  let (output, exitCode) = execCmdEx("osascript -e " & quoteShell(fetchScript))
  if exitCode != 0:
    echo "✗ Failed to read Reminders"
    echo output.strip()
    return

  if output.strip() == "NO_LIST":
    echo "✗ No \"" & RemindersListName & "\" list found in Reminders"
    echo "  Create it in Reminders, then share URLs to it from your phone"
    return

  # Parse and add URLs
  var items: seq[(string, string)] = @[]  # (url, title)
  for line in output.strip().splitLines():
    if line.strip() == "": continue
    let parts = line.split("\t", 1)
    let name = parts[0].strip()
    let rawBody = if parts.len > 1: parts[1].strip() else: ""
    let body = if rawBody == "missing value": "" else: rawBody
    # Figure out which field has the URL and which has the title
    var url = ""
    var title = ""
    if body.startsWith("http://") or body.startsWith("https://"):
      # Shortcut put URL in body, title in name
      url = body
      title = name
    elif name.startsWith("http://") or name.startsWith("https://"):
      # URL is the name, no separate title
      url = name
    else:
      # Search both fields for a URL
      for word in body.split():
        if word.startsWith("http://") or word.startsWith("https://"):
          url = word
          title = name
          break
      if url == "":
        for word in name.split():
          if word.startsWith("http://") or word.startsWith("https://"):
            url = word
            break
    if url != "":
      items.add((url, title))
    else:
      echo "⚠ Skipping (no URL found): " & name

  if items.len == 0:
    echo "📋 No new URLs in Reminders"
    return

  # Add each item
  for (url, title) in items:
    add(db, url, title)

  echo "📋 Pulled " & $items.len & " items from Reminders"

proc printHelp() =
  echo """
rl — a tiny reading list manager

Usage:
  rl add <url> [title]    Add a URL to your reading list
  rl list [-a]            Show unread items (-a to include done)
  rl open <id>            Open item in your browser
  rl done <id>            Mark item as read
  rl rm <id|range> [-a]   Remove item(s) (e.g. 3 or 4-10, -a includes done)
  rl top <id>             Move item to top of list
  rl bot <id>             Move item to bottom of list
  rl sync                 Sync reading list to Apple Notes
  rl pull                 Pull URLs from Apple Reminders
  rl help                 Show this help"""

proc main() =
  let args = commandLineParams()
  if args.len == 0:
    printHelp()
    return

  let db = open(getDbPath(), "", "", "")
  defer: db.close()
  initDb(db)

  let cmd = args[0].toLowerAscii()

  case cmd
  of "add":
    if args.len < 2:
      echo "Usage: rl add <url> [title]"
      return
    let url = args[1]
    let title = if args.len >= 3: args[2..^1].join(" ") else: ""
    add(db, url, title)
  of "list", "ls":
    let showAll = args.len >= 2 and args[1] in ["-a", "--all"]
    list(db, showAll)
  of "open":
    if args.len < 2:
      echo "Usage: rl open <id>"
      return
    open(db, args[1])
  of "done", "read":
    if args.len < 2:
      echo "Usage: rl done <id>"
      return
    done(db, args[1])
  of "rm", "remove":
    if args.len < 2:
      echo "Usage: rl rm <id|range> [-a]"
      return
    let rmAll = args.len >= 3 and args[2] in ["-a", "--all"]
    rm(db, args[1], rmAll)
  of "top":
    if args.len < 2:
      echo "Usage: rl top <id>"
      return
    top(db, args[1])
  of "bot", "bottom":
    if args.len < 2:
      echo "Usage: rl bot <id>"
      return
    bot(db, args[1])
  of "pull":
    pull(db)
  of "sync":
    sync(db)
  of "help", "--help", "-h":
    printHelp()
  else:
    echo fmt"Unknown command: {cmd}"
    printHelp()

when isMainModule:
  main()
