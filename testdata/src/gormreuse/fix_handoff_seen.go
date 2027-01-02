package internal

import "gorm.io/gorm"

// A function changes its parameter with a discarded statement and reads it.
// A Session at the root of the argument would make the statement change a
// copy, and the function's own query would lose the condition, even when
// nothing uses the root after the call (#467).

func handoffSeenFind(p *gorm.DB) {
	p.Where("tenant")
	p.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}

func handoffSeenOuter(p *gorm.DB) {
	handoffSeenFind(p)
}

func handoffSeenAdd(p *gorm.DB) {
	p.Where("tenant")
}

func handoffSeenAddFind(p *gorm.DB) {
	handoffSeenAdd(p)
	p.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}

func handoffSeenRecursive(p *gorm.DB, n int) {
	p.Where("tenant")
	if n == 0 {
		p.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
		return
	}
	handoffSeenRecursive(p, n-1) // want `\*gorm\.DB reused: second branch from mutable root`
}

type handoffSeenRepo struct{}

func (handoffSeenRepo) find(p *gorm.DB) {
	p.Where("tenant")
	p.Find(nil) // want `\*gorm\.DB reused: second branch from mutable root`
}

func handoffSeenByHelper(db *gorm.DB) {
	q := db.Model(nil)
	_ = q.Where("other")
	handoffSeenFind(q) // want `\*gorm\.DB reused: second branch from mutable root`
}

func handoffSeenByInnerHelper(db *gorm.DB) {
	q := db.Model(nil)
	_ = q.Where("other")
	handoffSeenOuter(q) // want `\*gorm\.DB reused: second branch from mutable root`
}

func handoffSeenAfterHelper(db *gorm.DB) {
	q := db.Model(nil)
	_ = q.Where("other")
	handoffSeenAddFind(q) // want `\*gorm\.DB reused: second branch from mutable root`
}

func handoffSeenByRecursion(db *gorm.DB) {
	q := db.Model(nil)
	_ = q.Where("other")
	handoffSeenRecursive(q, 2) // want `\*gorm\.DB reused: second branch from mutable root`
}

func handoffSeenByMethod(db *gorm.DB) {
	q := db.Model(nil)
	_ = q.Where("other")
	handoffSeenRepo{}.find(q) // want `\*gorm\.DB reused: second branch from mutable root`
}

func handoffSeenByDefer(db *gorm.DB) {
	q := db.Model(nil)
	_ = q.Where("other")
	defer handoffSeenFind(q) // want `\*gorm\.DB reused: second branch from mutable root`
}

// The closure of the function called in place reads the parameter.
func handoffSeenByClosure(db *gorm.DB) {
	q := db.Model(nil)
	_ = q.Where("other")
	func(p *gorm.DB) {
		f := func() { p.Find(nil) }
		p.Where("tenant")
		f() // want `\*gorm\.DB reused: second branch from mutable root`
	}(q) // want `\*gorm\.DB reused: second branch from mutable root`
}

// ===== FIXED =====

// The function only adds a condition, which nothing reads.
func handoffSeenByNobody(db *gorm.DB) {
	q := db.Model(nil)
	q.Find(nil)
	handoffSeenAdd(q) // want `\*gorm\.DB reused: second branch from mutable root`
}

// The statement changes the function's own copy, before the fix too.
func handoffSeenOnCopy(db *gorm.DB) {
	q := db.Model(nil)
	_ = q.Where("other")
	func(p *gorm.DB) {
		p = p.Session(&gorm.Session{})
		p.Where("none")
		p.Find(nil)
	}(q) // want `\*gorm\.DB reused: second branch from mutable root`
}
