package converge

import "gorm.io/gorm"

// Captured and merged parameters whose fix used to need another pass, or never
// settled (#453). TestPropertyFixSettles found them.

func capturedHand(db *gorm.DB) { db.Where("h").Find(nil) }

func capturedBuild(db *gorm.DB) *gorm.DB { return db.Where("b") }

// capturedReusedInClosure: the reuse is in the stored closure only, so the
// directive that the fix adds is needed. It was reported redundant.
func capturedReusedInClosure(db *gorm.DB) {
	f := func() {
		db.Where("f").Find(nil)
		db.First(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	}
	f()
}

// capturedOverwritten: nothing reads the parameter after the Where replaces
// it. It got a directive too, which was then redundant.
func capturedOverwritten(db *gorm.DB) {
	db = db.Where("a")
	func() {
		db.First(nil)
	}()
	db.Count(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}

// capturedOverwrittenBeforeCall: the closure is created before the Where, and
// called only after it.
func capturedOverwrittenBeforeCall(db, other *gorm.DB) {
	f := func() {
		db.First(nil)
		db.Count(nil) // want `\*gorm\.DB reused: second branch from mutable root`
	}
	db = other.Where("a")
	f()
}

// capturedOnExclusiveBranches: one value of db is read by one of the branches.
func capturedOnExclusiveBranches(db *gorm.DB, c func() bool) {
	for c() {
		if c() {
			db = capturedBuild(db)
			db.Count(nil)
		} else {
			db = db.Limit(1) // want `\*gorm\.DB reused: second branch from mutable root`
		}
		capturedHand(db) // want `\*gorm\.DB reused: second branch from mutable root`
	}
}

// capturedReplacedAfterQuery: the checker takes the last query for a second use
// of the value that the Count in the branch reads, so that value needs a
// Session in the same run.
func capturedReplacedAfterQuery(db *gorm.DB, c bool) {
	db = db.Session(&gorm.Session{})
	q := db.Where("a")
	q.Count(nil)
	if c {
		q = db.Where("b")
	}
	if c {
		q.Count(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		q = db.Where("c")
	}
	q.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}
