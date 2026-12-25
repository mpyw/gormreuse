package ormyfork

import (
	"github.com/ormy-go/ormy"
	"gorm.io/gorm"
)

// mixedReuse holds a value of each library, as code that moves from gorm to
// ormy does. Each root gets the Session of its own library.
func mixedReuse(old *gorm.DB, db *ormy.DB) {
	q := old.Where("x")
	r := db.Where("x")
	q.Find(nil)
	q.Count(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	r.Find(nil)
	r.Count(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}
