package internal

import "gorm.io/gorm"

// The fix of a value merged with a parameter that is immutable already (#453).

// declaredMergeKeepsOneDirective: the parameter needs no fix of its own. The
// fix used to add a second directive with every pass.
//
//gormreuse:immutable-param
func declaredMergeKeepsOneDirective(db *gorm.DB, c func() bool) {
	for c() {
		db = db.Where("a")
	}
	db.First(nil)
	db.Count(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}

// declaredMergeInClosure: the closure reuses the parameter, so the callers must
// pass an isolated value.
//
//gormreuse:immutable-param
func declaredMergeInClosure(db *gorm.DB) {
	f := func() {
		db.Where("f").Find(nil)
		db.First(nil)
	}
	f()
}

func declaredMergeCaller(db *gorm.DB) {
	declaredMergeInClosure(db.Where("x")) // want `mutable \*gorm\.DB passed to`
}
