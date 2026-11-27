# Obsidian Tasks

An [Omarchy](https://omarchy.org) bar widget for your
[Obsidian](https://obsidian.md) tasks: what is due in the bar, and on click
(or from a key binding) the list of open tasks. Change a task's status or add
a new one without opening Obsidian.

![Obsidian Tasks popup](preview.png)

It reads and writes plain Markdown in your vault, in the emoji format of the
[Tasks](https://publish.obsidian.md/tasks/) plugin, and follows that plugin's
settings when the vault has them: global filter, custom statuses, done and
cancelled dates.

- **In the bar**: the most urgent task overdue or due today, then `+N` for
  the others (`Call Paul +2`), cut to a length you choose. Or just a count,
  or the icon alone. In the bar's color like the other widgets.
- **Popup**: open tasks grouped into *Overdue*, *Today*, *Upcoming* and
  *No date*, sorted by date then priority. In-progress tasks are highlighted,
  repeating ones marked. Done and cancelled tasks on demand.
- **Status changes** follow the vault's status cycle (`[ ]` → `[x]`,
  `[/]` → `[x]`…) and stamp `✅ 2026-11-15` or `❌ 2026-11-15` like Tasks does.
- **Quick add** to an inbox note: `Call Paul @tomorrow !!` becomes
  `- [ ] #task Call Paul 🔼 📅 2026-11-16`.
- **Only the notes you want**: a list of notes and folders, the Tasks global
  filter, and a live filter by words, `#tags` or folder.
- Fast: no daemon, no index. A Python helper (standard library only) reads the
  notes when the popup opens and every few minutes, about 0.1 s for a vault
  of 1,500 notes.
- Private: the helper is run with argv only, never a shell string, and task
  text reaches it over stdin, never on its command line, so other local
  accounts cannot read it in `/proc`.
- Follows the Omarchy theme. English and French (Omarchy language, else the
  system locale).

## Install

```bash
omarchy plugin add https://github.com/snouhaud/obsidian-tasks.git --enable
```

The widget lands on the right of the bar. Move it with
`omarchy bar move io.github.snouhaud.tasks --section <section>`.

Requires only `python3` and `xdg-open`, both present on Omarchy.

Bind keys in `~/.config/hypr/bindings.lua`:

```lua
o.bind("SUPER + ALT + T", "Tasks", "omarchy-shell io.github.snouhaud.tasks toggle")
o.bind("SUPER + SHIFT + ALT + T", "New task", "omarchy-shell io.github.snouhaud.tasks addPrompt")
```

Both are free in Omarchy's default bindings (`SUPER + T` and
`SUPER + SHIFT + T` are taken).

## Settings

The cog in the popup (or `s` in the list) opens a settings screen:

- **Notes read**: pick notes and folders from a searchable list of the
  vault, each with its number of open tasks. Empty: the whole vault.
- **Tasks global filter**: on or off.
- **Note for new tasks**: picked from the vault's notes.
- **Display**: what the bar shows (due task, count or icon), the length of
  the task text, and how often the vault is reread.
- **Vault**: a folder, or empty for the vault Obsidian last had open.

Each change is saved at once to the widget's entry in
`~/.config/omarchy/shell.json`, through `omarchy bar set`. Open the screen
directly with `omarchy-shell io.github.snouhaud.tasks openSettings`.

The same keys can be edited by hand in `shell.json` (the shell reloads it on
save), or with `omarchy bar set io.github.snouhaud.tasks <key> <value>`:

| Key               | Default      | Meaning                                                               |
|-------------------|--------------|-----------------------------------------------------------------------|
| `vaultPath`       | `""`         | The vault folder. Empty: the vault Obsidian has open, or opened last   |
| `paths`           | `""`         | Notes and folders to read, comma-separated (`"Projects/, Inbox.md"`). Empty: the whole vault |
| `inboxNote`       | `"Inbox.md"` | Where new tasks go, relative to the vault. Created on the first add    |
| `useGlobalFilter` | `true`       | Only lines carrying the Tasks global filter (e.g. `#task`), if one is set |
| `refreshMinutes`  | `5`          | How often the bar count is refreshed                                   |
| `barShows`        | `"Task"`     | `Task` (the most urgent due task, then `+N`), `Due` (count overdue + today), `Open` (count all open tasks) or `Icon` |
| `barTextLength`   | `30`         | Longest task text in the bar, in characters (4 to 120)                  |

```json
{ "id": "io.github.snouhaud.tasks", "paths": "Work/, Inbox.md", "inboxNote": "Inbox.md" }
```

## Usage

| Action                | Effect                                                 |
|-----------------------|--------------------------------------------------------|
| Click                 | Open / close the list                                  |
| Right click           | Refresh                                                |
| Middle click          | Open the vault in Obsidian                             |
| Click a checkbox      | Next status                                            |
| Click a task          | Menu: check / uncheck, in progress, cancel, open in Obsidian |
| ↑ ↓ or `j` `k`        | Move between tasks                                     |
| Space or Enter        | Next status (the vault's cycle)                        |
| `x`                   | Done                                                   |
| `i`                   | In progress                                            |
| `-`                   | Cancelled                                              |
| `u`                   | Back to to-do                                          |
| `o`                   | Open the note in Obsidian (at the line with Advanced URI) |
| `a` or `n`            | Add a task                                             |
| `/` or `f`            | Filter                                                 |
| `d`                   | Show / hide done tasks                                 |
| `s` or `,`            | Settings                                               |
| `r`                   | Refresh                                                |
| Esc                   | Clear the filter, then close                           |

### Quick add

| You type                  | Written                         |
|---------------------------|---------------------------------|
| `@today` `@aujourdhui`    | `📅` today                       |
| `@tomorrow` `@demain`     | `📅` tomorrow                    |
| `@mon` … `@sun`, `@lun` … `@dim` | `📅` next such day        |
| `@+3d` `@+3j` `@+2w` `@+2s` | `📅` in 3 days / 2 weeks       |
| `@2026-12-01`             | `📅 2026-12-01`                  |
| `!!!` `!!` `!`            | `⏫` high, `🔼` medium, `🔽` low  |

The Tasks global filter is added in front when the vault has one; a created
date `➕` is added when the vault's Tasks settings ask for it.

From a script:

```bash
omarchy-shell io.github.snouhaud.tasks add "Call Paul @tomorrow !!"
omarchy-shell io.github.snouhaud.tasks count     # "<due>\t<open>"
omarchy-shell io.github.snouhaud.tasks refresh
omarchy-shell io.github.snouhaud.tasks openSettings
```

## How it works

`tasks.py` does all the file work; the QML only shows its answers.

- **Reading**: walks the chosen notes (skipping `.obsidian`, `.git`,
  `.trash` and hidden folders), ignores code blocks and frontmatter, and
  recognises `- [ ]`, `* [ ]`, `1. [ ]`, nested and quoted tasks. It reads
  the vault's `.obsidian/plugins/obsidian-tasks-plugin/data.json` for the
  global filter and statuses, and falls back to Tasks' defaults without it.
- **Writing is conditional**: a status change names the line *and* its exact
  text. If the note changed meanwhile, in Obsidian or by a sync, nothing is
  written and the list reloads. Files are replaced atomically and keep their
  line endings.
- **Repeating tasks** (`🔁`) are not completed here, since creating the next
  occurrence is Tasks' job: the widget asks you to open them in Obsidian.
  Their other statuses can still be changed.
- Nothing leaves the machine: no network access, nothing written outside the
  vault.

## Tests

```bash
python3 -m unittest tests/test_tasks.py
```

## Uninstall

```bash
omarchy plugin remove io.github.snouhaud.tasks
```

The plugin leaves nothing behind outside your vault.

## License

MIT
