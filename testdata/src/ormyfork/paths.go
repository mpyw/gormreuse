package ormyfork

import (
	"github.com/ormy-go/ormy"
	"github.com/ormy-go/ormy/clause"
)

// The analyzer knows these names by the path of their package, so each needs
// a case for ormy.

func pathOpen() {
	db, _ := ormy.Open(nil)
	db.Find(nil)
	db.Count(nil)
}

func pathExpr(db *ormy.DB) {
	db = db.Session(&ormy.Session{})
	sub := db.Where("x")
	db.Where("id IN (?)", ormy.Expr("?", sub)).Find(nil)
	db.Where("id NOT IN (?)", ormy.Expr("?", sub)).Find(nil)
	sub.Find(nil)
}

func pathClauseExpr(db *ormy.DB) {
	db = db.Session(&ormy.Session{})
	sub := db.Where("x")
	db.Where(clause.Expr{SQL: "id IN (?)", Vars: []interface{}{sub}}).Find(nil)
	db.Where(clause.Expr{SQL: "id NOT IN (?)", Vars: []interface{}{sub}}).Find(nil)
	sub.Find(nil)
}

//gormreuse:pure
func pathStatement(db *ormy.DB) {
	db.Statement.Distinct = true // want `pure function pollutes \*gorm\.DB argument by writing to it directly`
}
