# GraphQL::CParser

## 1.2.3

- Properly raise a parse error for out-of-range unicode escapes #5973

## 1.2.2

- Position: Treat CRLF as a single newline #5888
- Position: Fix column position after multiline block strings #5889

## 1.2.1

- Security: address quadratic time for certain input strings (GHSA-3r32-mxf7-5p83)

## 1.2.0

- Support Windows #5877

## 1.1.4

- Set `YYSTACK_USE_ALLOCA 1` to avoid use-after-free (GHSA-52mm-32rv-3rpg)

## 1.1.3

- Fix to disallow non-null sign (`!`) in fragment conditions #5347

## 1.1.2

- Fix to handle strings with null bytes #5193

## 1.1.1

- Add support for `Schema.max_query_string_tokens` #4929

## 1.1.0

- Drop support for Ruby 2.7 #4899
- Reduce allocation of repeated strings for identifiers when parsing schemas #4899

## 1.0.8

- Support directives on variable definitions, requires `graphql` 2.2.10+ #4847

## 1.0.5

- Properly parse integers with leading zeros as Integers, not Floats #4556

## 1.0.4

- Use UTF-8 encoding for static strings #4526

## 1.0.3

- Raise a `ParseError` on bad Unicode escapes (like the Ruby parser) #4514
- Force UTF-8 encoding (like the Ruby parser) #4467

## 1.0.2

- Remove `.y` and `.rl` files to avoid triggering build tasks during install

## 1.0.1

- Fix gem files (to include `ext`)

## 1.0.0

- Release GraphQL::CParser
