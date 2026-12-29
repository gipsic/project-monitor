# Changelog

## 1.8

- Live Claude limits, asked from Claude Code when it is installed and signed in (`claude auth login`)
- The pace line and reset times on Claude limits no longer need claude-usage
- Each limit says where its window is now, such as "day 3 of 7"

## 1.7

- Claude usage is built in: it is read from Claude Code's own session files and no longer needs claude-usage
- Choose a period (5 hours, 24 hours, 7 days, 30 days) and see what Claude was used on, by project, session or model
- Claude limits also come from the Claude desktop app when claude-usage is not running

## 1.6

- Clean: move folders that can be recreated, such as `node_modules`, from a project to the Trash
- Project sizes are measured again when you open the Disk space tab

## 1.5

- Claude limits show the current pace: a line marks how much of the window has passed

## 1.4

First public release.

- CPU, RAM and disk I/O by project, app and container
- AI agents with everything they started, and Claude limits and usage from claude-usage
- Projects found from project folders and Git repositories
- Docker Desktop, OrbStack, Colima and Rancher Desktop
- Disk space used by developer tools and projects, without counting APFS copies twice
- English and Thai
