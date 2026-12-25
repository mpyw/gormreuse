// Package ormydep returns mutable values of gorm and ormy, for a file that
// imports neither.
package ormydep

import (
	"github.com/ormy-go/ormy"
	"gorm.io/gorm"
)

var (
	gormDB *gorm.DB
	ormyDB *ormy.DB
)

func Gorm() *gorm.DB { return gormDB.Where("base") }

func Ormy() *ormy.DB { return ormyDB.Where("base") }
