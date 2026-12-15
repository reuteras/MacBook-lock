# SwiftLint version used by the SwiftLint job in .github/workflows/lint.yml.
# Dependabot (docker ecosystem) keeps the tag and digest up to date.
FROM ghcr.io/realm/swiftlint:0.65.1@sha256:f47e083201e47a136cda5ae847595bfe00226c444ca226fa74fa5dc648a9b057

# The lint only reads the checkout, so it runs without root.
USER nobody

# A one-shot command line tool, not a service: there is nothing to health check.
HEALTHCHECK NONE
