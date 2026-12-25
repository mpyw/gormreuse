package ormyfork

import "ormydep"

// noImport needs an import of each library. The two get different names.
func noImport() {
	q := ormydep.Gorm()
	r := ormydep.Ormy()
	q.Find(nil)
	q.Count(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	r.Find(nil)
	r.Count(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}
