# Project Monitor

A resource monitor for Macs that run AI agents. It shows, in the menu bar, which project and which
agent is using your CPU, RAM and disk, and how much of your Claude limit is left.

![The panel, sorted by CPU, with one project open](docs/panel.png)

Requires an Apple Silicon Mac with macOS 14 or later. The interface is in English and Thai.

## Install

    brew install --cask gipsic/tap/project-monitor

Or by hand:

1. Download the zip from [Releases](https://github.com/gipsic/project-monitor/releases/latest).
2. Unzip it and move `Project Monitor.app` to your Applications folder.
3. Open it. The numbers appear in the menu bar; click them for details.

CPU is a share of the whole Mac: 100% means every core is busy.

## AI agents

![The AI agent tab](docs/agents.png)

Each running agent is listed with everything it started: a test run or a build counts toward the
agent that launched it. Claude, Codex, Gemini, OpenCode, Aider, Cursor, Copilot and Qwen command
line agents are recognised.

**What Claude was used on** shows usage for the last 5 hours, 24 hours, 7 days or 30 days by project,
session or model. Click a row to see what is inside it. The numbers come from the session files Claude Code keeps in
`~/.claude/projects`, so there is nothing to set up. The first read can take a minute. Prices are
[API prices](https://platform.claude.com/docs/en/about-claude/pricing), not what a subscription bills. A
model without a known price is marked with `*` and counted as zero.

**Claude limits** are live when [Claude Code](https://code.claude.com) is installed and signed in with your
subscription. Run `claude auth login` once in Terminal. While the panel is open, the app asks Claude Code for the limits about once a
minute. This sends no prompt, uses none of your limit, and the app never sees your token. The request is not
a documented part of Claude Code, so a future version may stop answering it.

Without that, the app shows the last share the Claude desktop app stored. The 5-hour window is then worked
out from when you used Claude Code, and you set your weekly reset once, below the bars.

The line on each bar marks how much of the window has passed: when the bar is past the line, you are using
the limit faster than an even pace.

If [claude-usage](https://github.com/gipsic/claude-usage) runs on the same Mac, its limits are shown instead. If you changed the port of claude-usage:

    defaults write com.gipsic.project-monitor claudeUsagePort 4778

## Disk space

![The disk space tab](docs/space.png)

macOS counts most developer data as "System Data" without saying what it is. The Disk space tab
measures Docker, simulators, Xcode, package caches and more, next to the size of each project.

It shows two numbers. **File size** is what Finder and `du` report. **Freeable** is the least you get
back by deleting the folder. They differ because APFS copies share their blocks: a folder of copies
can report 54 GB and free almost nothing. 

**Clean** lists the folders in a project that its tools can create again: `node_modules`, `Pods`, `.next`,
`.gradle`, `target` and similar. A folder is listed only when Git ignores it, it holds no tracked file and
the file that recreates it, such as `package.json`, is next to it. Build output (`dist`, `build`, `target`)
is not selected, because it can hold a release you still need. Nothing moves until you press the button,
and everything goes to the Trash, so the space comes back when you empty it.

macOS asks for permission before the app reads some folders, such as Docker's data or the Desktop.
Those are only read when you press Measure. The size of other projects is refreshed
when you open the tab.

## Build

Needs Xcode or the Command Line Tools.

    ./build.sh      # creates build/Project Monitor.app
    ./test.sh       # runs the tests in a temporary home folder
    ./demo.sh       # draws the images in docs with made-up data

`build.sh` signs the app for this Mac only. To give the app to other people, make a release with an
App Store Connect API key that has the Developer role:

    APPLE_API_KEY=/path/to/AuthKey_XXXXXXXXXX.p8 APPLE_API_KEY_ID=XXXXXXXXXX \
      APPLE_API_ISSUER=<issuer id> ./release.sh --notarize

## How a process is matched to a project

1. Its working directory is inside a project folder (Settings > Project folders): the first level
   below that folder is the project. Common folders such as `~/Projects` and `~/Developer` are
   found automatically.
2. Its working directory is elsewhere in the home folder: the outermost Git repository is the project.
3. Otherwise it belongs to the project of the process that started it, or to its app.

Containers go to the project in their Compose label. Docker Desktop, OrbStack, Colima and
Rancher Desktop are supported.

## Limits

- Limits and usage are for Claude only. Other agents show CPU, RAM and disk.
- A process that keeps running after the command that started it has ended is no longer linked to its
  agent. It still counts toward its project. Containers are not counted toward an agent either.
- Claude usage covers Claude Code on this Mac for the last 30 days, not claude.ai or other computers.
- CPU used by `docker build` cannot be split by project. It is shown under the container engine.
- Disk I/O of swap, the kernel and processes owned by other users is shown as one line under macOS.
- RAM of processes owned by other users, such as WindowServer, is lower than in Activity Monitor.
- Claude session names come from files of the Claude desktop app. With several sessions in one
  folder, the name is that of the most recent one.
- The app cannot be sold on the Mac App Store: the App Sandbox blocks reading other processes.

## Privacy

The app itself sends nothing off the Mac. It only connects to container engines and claude-usage on this
Mac. For live limits it runs Claude Code, which asks Anthropic with its own sign-in.

To count usage it reads Claude Code's session files, and keeps token counts, models, folders and session
titles in `~/Library/Application Support/Project Monitor`. It never keeps the text of a conversation. It
shows short process names, never full command lines, because those can contain passwords.

## License

[MIT](LICENSE)
