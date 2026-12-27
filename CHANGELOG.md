# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.02] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Getting started, Results and copying and More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.01] - 2026-12-26
### Changed
- Tidier code behind the scenes: each place where the app quietly steps past a small problem (such as a picture or setting it can't read) now says why. Nothing changes in how the app works.
- Easier-to-see scrollbars in the light look: the scrollbar handle is now a darker shade, so it stands out from the window behind it. The dark look is unchanged.

## [1.00] - 2026-12-15
First release.

### Added
- Compares two folders (and the folders inside them) by name, size and date, with times within 2 seconds counted as the same, and can also compare what's inside files.
- Groups: Only on the left, Only on the right, Newer on the left, Newer on the right, Different and Same, with counts and sizes.
- Copy ticked files either way, with dates kept and no half-copied files if a copy is cancelled or fails.
- Sync both ways: copies everything missing or older on either side, never deletes.
- Recycle ticked files on either side (warns that network folders delete for good).
- Free-space check, progress bar and Cancel.
- Saved folder pairs, a skip list, sorting by name, size or date, and right-click to open a file's folder.
- Help, About, and Light, Dark or the same as Windows.