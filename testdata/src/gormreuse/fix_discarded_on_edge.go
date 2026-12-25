package internal

import "gorm.io/gorm"

// discardedChainOnOtherEdge: the Group("a") before the if merges with the one
// inside it, and is read again after it. A chain on it ends in a discarded
// Joins, which changes a mutable v2 and would not change a copy, so the fix
// gives that Group no Session. With `_ = v2.Joins("a")` it does
// (converge/merged_one_pass.go, #435).
func discardedChainOnOtherEdge(db, db2 *gorm.DB, c, d bool) {
	v1 := db.Group("a")
	if c {
		v2 := v1.Joins("a")
		if d {
			v1 = v2.Group("a")
		} else {
			v2.Joins("a")
		}
	} else {
		db2.Where("a")
	}
	v1.Take(nil)
	_ = v1.Joins("a") // want `\*gorm\.DB reused: second branch from mutable root`
}
