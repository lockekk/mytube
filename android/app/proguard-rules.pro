# R8 keep rules for the yt-dlp bridge.
#
# Flutter builds release APKs with R8 shrinking and obfuscation on, and
# nothing in the dependency chain below ships consumer rules of its own.
# Everything here exists because R8 cannot see a reflective use and so
# removes what it believes is dead.

# youtubedl-android unpacks its bundled Python and ffmpeg payloads — the
# zips shipped as *.so — with Apache Commons Compress. ZipFile pulls in
# ExtraFieldUtils, whose static initialiser registers every
# ZipExtraField implementation by calling newInstance() on the class.
# R8 sees no direct instantiation, strips the no-arg constructors, and
# register() then throws "class ... is not a concrete class". The
# resulting ExceptionInInitializerError kills YoutubeDL.init(), so the
# app starts but every download path is dead.
-keep class org.apache.commons.compress.archivers.zip.** { *; }
-dontwarn org.apache.commons.compress.**

# The bridge calls execute(), version() and updateYoutubeDL(). Those
# paths reflect over the library's own request/response and enum types —
# R8 had already removed YoutubeDL$UpdateStatus, which the bridge reads
# to report the update result.
-keep class com.yausername.** { *; }

# updateYoutubeDL() parses the GitHub release JSON with Jackson, which
# is reflection all the way down.
-keep class com.fasterxml.jackson.** { *; }
-keepclassmembers class * {
    @com.fasterxml.jackson.annotation.* *;
}
-dontwarn com.fasterxml.jackson.**
