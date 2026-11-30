# JPortal for Mac

An **unofficial, early native macOS companion** for JIIT students. This project brings a small part of the JPortal experience to Mac in a SwiftUI app.

> **Work in progress:** this app is incomplete. The current build includes **Attendance** and **Exam Datesheet** only. Other JPortal sections have not been ported yet. The datesheet and seat/room display are newly implemented and still need more real-world verification.

## What works today

- Sign in through the JIIT portal's Google sign-in flow.
- Browse attendance by semester and open a subject for its day-by-day class history.
- View a color-coded attendance calendar, per-day class details, L/T/P component percentages, and attendance trend guidance.
- View exam papers merged across exam events for the selected semester.
- See the room and seat when JIIT provides them; otherwise the app labels the information as pending.
- Refresh portal data and sign out.

## Not implemented yet

This is a focused first Mac build, not a complete replacement for the Android app or JIIT portal. Sections such as marks, grades, SGPA/CGPA, profile, fees, feedback, and planner are not included.

## Download and install

1. Download [`JPortal-Mac.zip`](JPortal-Mac.zip) from this repository (or from the latest GitHub Release, when available).
2. Unzip it and move **JPortal Mac.app** to **Applications**.
3. Open the app and sign in with your JIIT Google account.
4. Choose Attendance or Exams from the sidebar. In Attendance, select a subject to see its daily details.

### Requirements

- Apple silicon Mac
- macOS 14 or later
- Internet access and an active JIIT Google account

The included app is ad-hoc signed for personal use, not Developer ID notarized. If macOS blocks the first launch, Control-click the app in Finder, choose **Open**, then confirm. Only install builds you trust.

## Build from source

The project is a single Swift source file with the standard macOS frameworks. To build it on an Apple silicon Mac with Xcode Command Line Tools installed:

```sh
./scripts/build-app.sh
```

The script creates `dist/JPortal Mac.app` and `dist/JPortal-Mac.zip`. The locally built app is ad-hoc signed and is not notarized.

## Privacy

Sign-in and data requests go directly between the app and JIIT's portal. The portal session is stored in macOS Keychain. This project does not provide its own account service. Review the source before using or distributing a build.

## Project status and feedback

This is an independent community port and is not affiliated with or endorsed by JIIT. Portal APIs and behavior can change, so some features may stop working without notice. Please include your macOS version, app version, and a description of the affected screen when reporting a bug. **Never post your password, Google sign-in codes, session data, or student ID in a public issue.**

## Credits and license

The Android JPortal project is by Harsh Sharma and is licensed under **GNU GPL v3.0 only**. The original app's design is credited to Yash Malik. This Mac port also draws on protocol knowledge from `jsjiit` and `pyjiit`; see [NOTICE.md](NOTICE.md) for attribution and license details. The included `LICENSE` contains the GPL v3 text.

This repository is an independent port; it is not the original Android app repository. See `NOTICE.md` before redistributing.
