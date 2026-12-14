package gormreuse_test

import (
	"fmt"
	"os/exec"
	"strings"
)

// cgoUnavailable returns why the cgofile fixtures cannot be loaded, or "" when
// cgo is enabled and its C compiler is on PATH.
//
//declscope:shared // TestAnalyzer and goldenPackages leave cgofile out with it
func cgoUnavailable() string {
	out, err := exec.Command("go", "env", "CGO_ENABLED", "CC").Output()
	if err != nil {
		return fmt.Sprintf("go env failed: %v", err)
	}
	env := strings.Fields(string(out))
	if len(env) < 2 || env[0] != "1" {
		return "cgo is disabled"
	}
	if _, err := exec.LookPath(env[1]); err != nil {
		return fmt.Sprintf("no C compiler: %v", err)
	}
	return ""
}
