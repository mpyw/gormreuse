// Package ormyfork tests ormy, a fork of gorm, under its own package name.
package ormyfork

import "github.com/ormy-go/ormy"

func ormyReuse(db *ormy.DB) {
	q := db.Where("x")
	q.Find(nil)
	q.Count(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}

func ormySession(db *ormy.DB) {
	q := db.Where("x").Session(&ormy.Session{})
	q.Find(nil)
	q.Count(nil)
}

// OrmyParam may have callers in other packages, so its parameter gets a
// Session of ormy.
func OrmyParam(db *ormy.DB) { // want OrmyParam:`gormreuse finisher-only\[0\]`
	db.Find(nil)
	db.Count(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}
