#!/bin/bash
# Informational: print the defect density (blended view) in the full local CI. It never
# fails the build: only a release is gated, and only on FIELD defects (see
# DEFECT_DENSITY_KIT.md "Source segmentation"). Runs under ci-local.sh, not on every commit.
scripts/defect-density.sh --source review,incident,prod || true
exit 0
