package fix

import (
	"testing"

	"golang.org/x/tools/go/ssa"
)

// TestMergeAssignsUnreadNotACall covers a merged value that nothing reads and
// that no call returned, such as a parameter: no statement assigns it.
func TestMergeAssignsUnreadNotACall(t *testing.T) {
	if (&Generator{}).mergeAssignsUnread(&ssa.Parameter{}) {
		t.Error("mergeAssignsUnread(parameter) = true, want false")
	}
}
