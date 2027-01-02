package internal

import "gorm.io/gorm"

// A discarded statement runs on a variable that may hold an isolated value.
// There it has no effect, and q = q.Where("a") would add the condition to the
// queries after it (#468). So none of these has a fix.

func discardedOnMaybeIsolated(db *gorm.DB, c bool) {
	q := db.Session(&gorm.Session{})
	if c {
		q = q.Where("b")
	}
	q.Where("a")
	q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}

// The first iteration reads the isolated value.
func discardedOnIsolatedInLoop(db *gorm.DB) {
	q := db.Session(&gorm.Session{})
	for range 2 {
		q.Where("a")
		q.Find(nil)      // want `\*gorm\.DB reused: second branch from mutable root`
		q = q.Where("b") // want `\*gorm\.DB reused: second branch from mutable root`
	}
}

// The closure captures q, so SSA has no Phi for it.
func discardedOnMaybeIsolatedInClosure(db *gorm.DB, c bool) {
	q := db.Session(&gorm.Session{})
	if c {
		q = q.Where("b")
	}
	func() {
		q.Where("a")
		q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	}()
}

// A closure stores the isolated value.
func discardedAfterClosureIsolates(db *gorm.DB, c bool) {
	q := db.Where("x")
	func() {
		if c {
			q = q.Session(&gorm.Session{})
		}
	}()
	q.Where("a")
	q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}

// So does a closure in a closure.
func discardedAfterInnerClosureIsolates(db *gorm.DB, c bool) {
	q := db.Where("x")
	func() {
		func() {
			if c {
				q = q.Session(&gorm.Session{})
			}
		}()
	}()
	q.Where("a")
	q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}

// ===== FIXED =====

// Each value that q may hold is mutable, so the statement always has an effect.
func discardedOnMergedMutable(db *gorm.DB, c bool) {
	q := db.Order("o")
	if c {
		q = q.Where("b")
	}
	q.Where("a")
	q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}

// No method runs on the nil value.
func discardedOnMaybeNil(db *gorm.DB, c bool) {
	var q *gorm.DB
	if c {
		q = db.Where("b")
	}
	q.Where("a")
	q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}

// The closure never reads the isolated value.
func discardedAfterIsolatedInClosure(db *gorm.DB) {
	q := db.Session(&gorm.Session{})
	q = q.Where("b")
	func() {
		q.Where("a")
		q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	}()
}

// The closure stores an isolated value in another variable only.
func discardedAfterClosureIsolatesOther(db, other *gorm.DB) {
	q := db.Where("x")
	func() {
		q = q.Where("b")
		other = other.Session(&gorm.Session{})
	}()
	q.Where("a")
	q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	other.Find(nil)
}
