---
name: review-pins
description: Check whether temporary Home Manager packages still need nixpkgs master, including whether updating unstable would allow removing a pin.
---

# Review Home Manager package pins

Run `just home-package-pins` from the dotfiles root. Each result gives the recorded minimum version, the locked unstable and master versions, and a status. An empty result means there are no pins.

- For `remove`, locked unstable already meets the minimum. Report `just home-package-source <package> unstable`.
- For `keep` or `unknown`, run `just package-versions <package>` to check upstream. If `upstreamUnstableMeetsMinimum` is true, tell the user to run `just update nixpkgs` and review again before removing the pin. If false, upstream unstable still falls short. If null or the command fails, report that the upstream check is inconclusive.
- If locked master is below the recorded minimum, report that the current pin also falls short. Report unavailable versions as unknown.

Include the observed versions in the report. The review is read-only. Update inputs or remove pins only if the user requests it. Removing the last pin also drops the master input.
