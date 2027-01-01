package internal

import "gorm.io/gorm"

// A variable that a closure captures is reused in the closure, and a discarded
// statement in another function changes it. A Session at the root would make
// the statement change a copy, and the queries of the closure would lose its
// condition. So none of these has a fix, except the last.

func discardedAroundClosure(db *gorm.DB) {
	q := db.Model(nil)
	q.Where("tenant")
	f := func() {
		q.Find(nil)
		q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	}
	f() // want `\*gorm\.DB reused: second branch from mutable root`
}

func discardedAroundClosureOnParam(db *gorm.DB) {
	db.Where("tenant").Order("a")
	f := func() {
		for range 3 {
			db.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		}
	}
	f() // want `\*gorm\.DB reused: second branch from mutable root`
}

func discardedAroundClosureOnAlias(db *gorm.DB) {
	q := db.Model(nil)
	r := q
	r.Where("tenant")
	f := func() {
		q.Find(nil)
		q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	}
	f() // want `\*gorm\.DB reused: second branch from mutable root`
}

func discardedAroundClosureByMethodValue(db *gorm.DB) {
	q := db.Model(nil)
	where := q.Where
	where("tenant")
	f := func() {
		q.Find(nil)
		q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	}
	f() // want `\*gorm\.DB reused: second branch from mutable root`
}

func discardedInOtherClosure(db *gorm.DB) {
	q := db.Model(nil)
	add := func() {
		q.Where("tenant")
	}
	f := func() {
		q.Find(nil)
		q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	}
	add()
	f() // want `\*gorm\.DB reused: second branch from mutable root`
}

// The discarded statement changes the value that the variable holds after the
// Order. The fix of db would give that value a Session too.
func discardedOnMergedValue(db *gorm.DB, c func() bool) {
	for c() {
		db.Where("f").Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		add := func() {
			db.Where("tenant")
		}
		db = db.Order("a") // want `\*gorm\.DB reused: second branch from mutable root`
		add() // want `\*gorm\.DB reused: second branch from mutable root`
	}
}

// Dropping the result with _ says that the condition is not meant for q.
func blankAroundClosure(db *gorm.DB) {
	q := db.Model(nil)
	_ = q.Where("other")
	f := func() {
		q.Find(nil)
		q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	}
	f() // want `\*gorm\.DB reused: second branch from mutable root`
}
