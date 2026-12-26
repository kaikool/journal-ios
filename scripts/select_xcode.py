"""Print the path of the newest Xcode in /Applications.

The CI image ships several Xcodes. The app targets iOS 26 (native Liquid Glass) and needs its SDK,
so the build always takes the highest version available rather than a hard-coded one.
"""
import glob
import os
import plistlib

best = None
for app in sorted(glob.glob("/Applications/Xcode*.app")):
    try:
        with open(os.path.join(app, "Contents", "Info.plist"), "rb") as fh:
            version = plistlib.load(fh).get("CFBundleShortVersionString", "0.0")
    except Exception:
        version = "0.0"
    key = tuple(int(part) for part in version.split(".") if part.isdigit())
    if best is None or key > best[0]:
        best = (key, app)

print(best[1] if best else "/Applications/Xcode.app")
