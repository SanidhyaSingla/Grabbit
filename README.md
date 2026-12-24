# Grabbit

A macOS app that lets you control windows using hand gestures from your MacBook camera. Make a fist to grab a window, then swipe left or right to throw it between displays.

## What It Does

- **Grab** - Make a fist to catch the active window
- **Throw** - Swipe your hand left or right to move the window to another connected display
- **Camera only** - Uses your MacBook's built-in camera, no extra hardware

## Installation

### Download

1. Download the latest **Grabbit.dmg** from the releases page
2. Open the DMG file
3. Drag **Grabbit.app** to your **Applications** folder
4. Right-click Grabbit.app → **Open** (first time only, due to macOS security)

### Permissions Required

After opening the app, you must grant two permissions:

1. **Camera Access** - Click "OK" when prompted during first launch
2. **Accessibility Access** - Go to:
   - System Settings → Privacy & Security → Accessibility
   - Turn **ON** "Grabbit" (or the running process)
   - This allows the app to control and move windows

## Usage

### Gestures

| Gesture | Action |
|---------|--------|
| Make a fist | Grab the active window |
| Swipe hand left | Throw window to left display |
| Swipe hand right | Throw window to right display |
| Open hand | Release the grab |

### How It Works

1. Camera feeds into hand-pose detection
2. Fist detection based on finger tip distance
3. Throw gesture detected by wrist velocity/direction
4. Window repositioned using macOS Accessibility API

## Prerequisites

- macOS 13.0 or later
- MacBook with built-in camera

## Distribution

This app is distributed as a macOS disk image (.dmg). 

- Download the .dmg and open it
- Drag Grabbit.app to Applications
- Follow the permission steps above
- Updates are posted to the releases page as new versions are published

---

Built with Swift, AVFoundation, and Vision framework.
