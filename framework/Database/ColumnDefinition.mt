// framework/Database/ColumnDefinition.mt
// Fluent column definition shared by Schema Blueprint (multi-dialect DDL).

public class ColumnDefinition {
    public let name;
    public let kind;  // id | string | text | integer | float | boolean
    public let len;  // varchar length for string columns
    public let is_primary;
    public let is_unique;
    public let is_nullable;
    public let default_value;
    public let precision;
    public let scale;

    fn new (name: string, kind: string, len: int = 255) {
        self.name = name;
        self.kind = kind;
        self.len = len;
        self.is_primary = false;
        self.is_unique = false;
        self.is_nullable = false;
        self.default_value = null;
        self.precision = 12;
        self.scale = 2;
    }

    public fn unique(self) -> ColumnDefinition {
        self.is_unique = true;
        return self;
    }

    public fn nullable(self) -> ColumnDefinition {
        self.is_nullable = true;
        return self;
    }

    public fn default(self, val: any) -> ColumnDefinition {
        self.default_value = val;
        return self;
    }

    // Per-dialect base type mapping
    fn base_sql(self, dialect: string) -> string {
        let is_pg = dialect == "postgres" or dialect == "ysbase";
        if self.kind == "id" {
            if is_pg {
                return "SERIAL PRIMARY KEY";
            }
            if dialect == "mysql" {
                return "INT AUTO_INCREMENT PRIMARY KEY";
            }
            return "INTEGER PRIMARY KEY AUTOINCREMENT";
        }
        if self.kind == "string" {
            let col_len = self.len;
            if is_pg or dialect == "mysql" {
                return "VARCHAR({col_len})";
            }
            return "TEXT";
        }
        if self.kind == "text" {
            return "TEXT";
        }
        if self.kind == "integer" {
            if dialect == "mysql" {
                return "INT";
            }
            return "INTEGER";
        }
        if self.kind == "bigint" {
            if is_pg or dialect == "mysql" {
                return "BIGINT";
            }
            return "INTEGER";  // SQLite INTEGER is 64-bit already
        }
        if self.kind == "decimal" {
            // Exact numeric where the engine supports it. SQLite has no
            // DECIMAL: it maps to INTEGER minor units by convention (the
            // application stores money as integer minor units anyway).
            if dialect == "sqlite" {
                return "INTEGER";
            }
            let prec = self.precision;
            let sc = self.scale;
            return "NUMERIC({prec},{sc})";
        }
        if self.kind == "float" {
            if is_pg {
                return "DOUBLE PRECISION";
            }
            if dialect == "mysql" {
                return "DOUBLE";
            }
            return "REAL";
        }
        if self.kind == "boolean" {
            // The runtime SQL binder does not accept bool parameters, so
            // flags are stored as 0/1 integers on EVERY dialect (including
            // PostgreSQL/MySQL/YSBASE). This keeps inserts/updates portable.
            if dialect == "mysql" {
                return "TINYINT(1)";
            }
            return "INTEGER";
        }
        // Native YSBASE / PostgreSQL rich types
        if self.kind == "jsonb" {
            if is_pg {
                return "JSONB";
            }
            if dialect == "mysql" {
                return "JSON";
            }
            return "TEXT";
        }
        if self.kind == "vector" {
            if dialect == "ysbase" {
                return "VECTOR";
            }
            return "TEXT";
        }
        if self.kind == "tsvector" {
            if is_pg {
                return "TSVECTOR";
            }
            return "TEXT";
        }
        if self.kind == "point" {
            if is_pg {
                return "POINT";
            }
            return "TEXT";
        }
        if self.kind == "box" {
            if is_pg {
                return "BOX";
            }
            return "TEXT";
        }
        if self.kind == "uuid" {
            if is_pg {
                return "UUID";
            }
            if dialect == "mysql" {
                return "CHAR(36)";
            }
            return "TEXT";
        }
        if self.kind == "bytea" {
            if is_pg {
                return "BYTEA";
            }
            return "BLOB";
        }
        if self.kind == "int_array" {
            if is_pg {
                return "INT8[]";
            }
            return "TEXT";
        }
        if self.kind == "text_array" {
            if is_pg {
                return "TEXT[]";
            }
            return "TEXT";
        }
        return "TEXT";
    }

    public fn to_sql(self, dialect: string = "sqlite") -> string {
        let parts = [self.name, self.base_sql(dialect)];
        if self.is_unique {
            parts.push("UNIQUE");
        }
        if not self.is_nullable and not self.is_primary {
            parts.push("NOT NULL");
        }
        if self.default_value != null {
            let def_val = self.default_value;
            if type_of(def_val) == "string" {
                parts.push("DEFAULT '{def_val}'");
            } elif type_of(def_val) == "bool" {
                // Boolean columns are integers on every dialect.
                if def_val {
                    parts.push("DEFAULT 1");
                } else {
                    parts.push("DEFAULT 0");
                }
            } else {
                parts.push("DEFAULT {def_val}");
            }
        }
        return parts.join(" ");
    }
}
