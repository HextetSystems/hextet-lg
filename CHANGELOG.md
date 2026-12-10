# Changelog

## Unreleased

### Added

- Allow a configurable Cymru-compatible DNS zone for ASN metadata, retaining Team Cymru as the default. Persisted caches are scoped to the configured zone.
- Accept unavailable ASN metadata fields, including `NA` values.

## v1.1.2 — 2026-11-12

### Security and fixes

- Prevent caller-supplied BGP path map data from scheduling ASN lookups.
- Report neighbor-list and session-summary backend outcomes independently on the Neighbors page.
- Clarify deployment security guidance and correct public route documentation.

### Validation

- Add regression coverage for map-triggered ASN lookup prevention, summary reporting, and public route registration.
