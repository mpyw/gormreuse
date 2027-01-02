package internal

import "gorm.io/gorm"

func mergedValueBuild(db *gorm.DB) *gorm.DB { return db.Where("b") }

// mergedValueAfterLoop: db at the end is the parameter or a result of
// mergedValueBuild, and the Find before it reads the same value. The Count is
// the parameter's first use (#454).
func mergedValueAfterLoop(db *gorm.DB) {
	for range 3 {
		db = mergedValueBuild(db)
		for range 3 {
			db.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		}
	}
	db.Count(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}

// mergedValueDefer: as mergedValueAfterLoop, with the last use deferred.
func mergedValueDefer(db *gorm.DB) {
	for range 3 {
		db = mergedValueBuild(db)
		for range 3 {
			db.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		}
	}
	defer db.Count(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}

// mergedValueGo: as mergedValueAfterLoop, with the last use in a goroutine.
func mergedValueGo(db *gorm.DB) {
	for range 3 {
		db = mergedValueBuild(db)
		for range 3 {
			db.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		}
	}
	go db.Count(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}

// mergedValueDeferFirst: the deferred Count reads the value of the Find after
// it, and runs last.
func mergedValueDeferFirst(db *gorm.DB) {
	for range 3 {
		db = mergedValueBuild(db)
		defer db.Count(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		db.Find(nil)
	}
}

// mergedValueClosure: the variable is captured, so it lives in memory, and the
// closure with one call reads the value that the loop left.
func mergedValueClosure(db *gorm.DB) {
	for range 3 {
		db = mergedValueBuild(db)
		for range 3 {
			db.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		}
	}
	func() {
		db.Count(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	}()
}

// mergedValueBoxed: the value is handed on in an interface.
func mergedValueBoxed(db *gorm.DB, take func(any)) {
	for range 3 {
		db = mergedValueBuild(db)
		for range 3 {
			db.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		}
	}
	take(db) // want `\*gorm\.DB reused: second branch from mutable root`
}

// mergedValueAddress: the call gets the address of the variable.
func mergedValueAddress(db *gorm.DB, take func(**gorm.DB)) {
	for range 3 {
		db = mergedValueBuild(db)
		for range 3 {
			db.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		}
	}
	take(&db) // want `\*gorm\.DB reused: second branch from mutable root`
}

// mergedValueDeferAddress: as mergedValueAddress, with the call deferred.
func mergedValueDeferAddress(db *gorm.DB, take func(**gorm.DB)) {
	for range 3 {
		db = mergedValueBuild(db)
		for range 3 {
			db.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		}
	}
	defer take(&db) // want `\*gorm\.DB reused: second branch from mutable root`
}

// mergedValueReadAfterElse: the else block comes after the join in go/ssa, so
// the Debug is handled before the Find that uses db.
func mergedValueReadAfterElse(db *gorm.DB, c bool) *gorm.DB {
	if c {
		db = db.Where("a")
	} else {
		db.Find(nil)
	}
	return db.Debug() // want `\*gorm\.DB reused: second branch from mutable root`
}

// mergedValueReplaced: the variable gets another value before the last use,
// so that use reads none of the merged ones.
func mergedValueReplaced(db, other *gorm.DB) {
	for range 3 {
		db = mergedValueBuild(db)
		for range 3 {
			db.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		}
	}
	db = other
	db.Count(nil)
}

// mergedValueStored: db lives in memory, and the call of again stores a new
// value to it. So the last statement does not read the value that Order read.
func mergedValueStored(db *gorm.DB, c func() bool) {
	for range 3 {
		if c() {
			db = mergedValueBuild(db)
		}
		if c() {
			db = db.Where("a")
			again := func() {
				db = db.Joins("a")
			}
			if c() {
				_ = db.Order("a")
			}
			again() // want `\*gorm\.DB reused: second branch from mutable root`
		}
	}
	db = db.Joins("a")
}

// mergedValueMade: each round makes the value that the if reads, and
// reads it on one of two branches.
func mergedValueMade(db *gorm.DB, c func() bool) {
	s := db.Session(&gorm.Session{})
	q := s.Debug()
	for range 3 {
		if c() {
			q.First(nil)
			q = q.Limit(1) // want `\*gorm\.DB reused: second branch from mutable root`
		}
		q = q.Order("a") // want `\*gorm\.DB reused: second branch from mutable root`
		if c() {
			q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		} else {
			q.Where("f").Find(nil)
			q = s.Order("a")
		}
	}
}

// mergedValueSession: the value may also be a Session result, which has no
// reuse, and the fix leaves it alone.
func mergedValueSession(db *gorm.DB) {
	for range 3 {
		db = mergedValueBuild(db).Session(&gorm.Session{})
		for range 3 {
			db.Find(nil)
		}
	}
	db.Count(nil)
}
