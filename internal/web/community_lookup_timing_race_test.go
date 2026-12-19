//go:build race

package web

// Race instrumentation adds substantial overhead to this end-to-end rendering
// measurement. Keep the ordinary performance bound unchanged and allow twice
// that bound only in race-enabled test binaries.
const communityLookupTimingMultiplier = 2
