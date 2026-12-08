# Changelog

## 1.1.0 — 2026-12-08

- Settings: the length of the task text in the bar is typed freely (or set with the arrows), from 4 to 120 characters, instead of four fixed buttons.
- Tags (other than the global filter) show only on the task's second line, no longer in its text; a task made only of tags keeps them.
- Tooltip: the task list is aligned to the left.

## 1.0.2 — 2026-11-27

- Security: edits and additions open the note's folder component by component from the vault and write relative to it, so a folder swapped for a symbolic link can no longer redirect a write outside the vault. Notes or folders that are symbolic links are refused for writing, and so is `..`.

## 1.0.1 — 2026-11-16

- Security: task text reaches the helper on standard input, never as a command-line argument other local accounts could read.

## 1.0.0 — 2026-11-15

- Clicking a task's checkbox moves it to the next status; clicking elsewhere on the task opens a menu.
- Settings screen: notes and folders read, note that receives new tasks, Tasks global filter, what the bar shows.
- The bar shows the most urgent task due or overdue, then +N, with an adjustable text length.
- Bar color like the other widgets; empty checkboxes are ignored; Advanced URI link to open a task in Obsidian.
- README, preview from a demo vault, static tests.

## 0.1.0 — 2026-11-15

First version.
