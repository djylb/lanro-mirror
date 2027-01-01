# Lanro release mirror

This repository holds the files of published Lanro releases, so that a CDN can
serve them. There is no source code here, and nothing is built here.

- Tag `vX.Y.Z`: the programs of one version. Files of 20 MB or more are split into
  numbered parts. Join them in order to get the original file.
- Tag `android-vX.Y.Z`: the Android packages.
- Branch `channel`: the signed documents that updates read, and the official `install.sh` and `install.ps1` scripts.

A scheduled workflow copies the files from the releases of the main
repository. It checks the signature of the documents first and every file
against them. Installed programs do the same before they install an update.

Please report problems in the main repository.
