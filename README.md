# Project Monitor

A macOS menu bar app that shows which project is using your CPU, RAM and disk.

![The panel, sorted by CPU, with one project open](docs/panel.png)

Requires an Apple Silicon Mac with macOS 14 or later. The interface is in English and Thai.

## Install

1. Download the zip from [Releases](https://github.com/gipsic/project-monitor/releases/latest).
2. Unzip it and move `Project Monitor.app` to your Applications folder.
3. Open it. The numbers appear in the menu bar; click them for details.

CPU is a share of the whole Mac: 100% means every core is busy.

## Disk space

![The disk space tab](docs/space.png)

macOS counts most developer data as "System Data" without saying what it is. The Disk space tab
measures Docker, simulators, Xcode, package caches and more, next to the size of each project.

It shows two numbers. **File size** is what Finder and `du` report. **Freeable** is the least you get
back by deleting the folder. They differ because APFS copies share their blocks: a folder of copies
can report 54 GB and free almost nothing. The app only measures. It never deletes files.

macOS asks for permission before the app reads some folders, such as Docker's data or the Desktop.
Those are only read when you press Measure. The size of other projects is refreshed once a day,
when you open the panel.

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

- CPU used by `docker build` cannot be split by project. It is shown under the container engine.
- Disk I/O of swap, the kernel and processes owned by other users is shown as one line under macOS.
- RAM of processes owned by other users, such as WindowServer, is lower than in Activity Monitor.
- Claude session names come from files of the Claude desktop app. With several sessions in one
  folder, the name is that of the most recent one.
- The app cannot be sold on the Mac App Store: the App Sandbox blocks reading other processes.

## Privacy

Nothing leaves the Mac. The app only connects to local container engine sockets. It shows
short process names, never full command lines, because those can contain passwords.

## License

[MIT](LICENSE)
