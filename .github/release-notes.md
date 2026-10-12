> [!IMPORTANT]
> **On a Mac, run this once after installing.** MyTube isn't signed by
> Apple, so macOS refuses to open it, usually saying it is damaged. Drag
> MyTube to Applications, then paste this into Terminal:
> ```
> xattr -dr com.apple.quarantine /Applications/MyTube.app
> ```
> Do it again after installing each new version.

## Which file do I download?

| Your device | Download |
| --- | --- |
| **Android** phone, Android 7 or newer | [`MyTube_{{VERSION}}_android_arm64.apk`](https://github.com/lockekk/mytube/releases/download/{{TAG}}/MyTube_{{VERSION}}_android_arm64.apk) |
| **Linux**, any recent distro | [`MyTube_{{VERSION}}_linux_x64.AppImage`](https://github.com/lockekk/mytube/releases/download/{{TAG}}/MyTube_{{VERSION}}_linux_x64.AppImage) |
| **Linux**, Debian or Ubuntu | [`MyTube_{{VERSION}}_linux_x64.deb`](https://github.com/lockekk/mytube/releases/download/{{TAG}}/MyTube_{{VERSION}}_linux_x64.deb) |
| **Mac** with Apple silicon, macOS 13 or newer | [`MyTube_{{VERSION}}_macos_arm64.dmg`](https://github.com/lockekk/mytube/releases/download/{{TAG}}/MyTube_{{VERSION}}_macos_arm64.dmg) |

Pick one. The [README](https://github.com/lockekk/mytube#install) shows
how to install each and how to use MyTube, and `SHA256SUMS.txt` lets you
check a download arrived intact.

---
