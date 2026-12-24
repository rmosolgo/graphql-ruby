# frozen_string_literal: true
require "timeout"

module TokenMethods
  refine Array do
    def name
      self[0]
    end

    def value
      self[3]
    end

    def to_s
      self[3]
    end

    def line
      self[1]
    end

    def col
      self[2]
    end

    def inspect
      "(#{name} #{value.inspect} [#{line}:#{col}])"
    end
  end
end

using TokenMethods

module LexerExamples
  def self.included(child_mod)
    child_mod.module_eval do
      describe ".tokenize" do
        let(:query_string) {%|
          {
            query getCheese {
              cheese(id: 1) {
                ... cheeseFields
              }
            }
          }
        |}
        let(:tokens) { subject.tokenize(query_string) }

        # Ruby counts a BOM as one character; C counts its three UTF-8 bytes.
        [
          ["\uFEFF{ field }", [2, 4, 10], [4, 6, 12]],
          ["{\uFEFFfield\uFEFF}", [1, 3, 9], [1, 5, 13]],
          ["{ field }\uFEFF", [1, 3, 9], [1, 3, 9]],
          ["\uFEFF\uFEFF, \r\n\t{\uFEFF field }\uFEFF", [2, 5, 11], [2, 7, 13]],
          [" \t,\uFEFF \uFEFF\t{ \uFEFF,\tfield \uFEFF }", [8, 13, 21], [12, 19, 29]],
        ].each do |query, ruby_columns, c_columns|
          it "ignores byte order marks in #{query.inspect}" do
            tokens = subject.tokenize(query)
            assert_equal [:LCURLY, :IDENTIFIER, :RCURLY], tokens.map(&:name)
            assert_equal ["{", "field", "}"], tokens.map(&:value)
            expected_columns = subject == GraphQL::Language::Lexer ? ruby_columns : c_columns
            assert_equal expected_columns, tokens.map(&:col)
          end
        end

        it "keeps byte order marks inside quoted and block strings" do
          tokens = subject.tokenize("\"a\uFEFFb\" \"\"\"c\uFEFFd\"\"\"")
          assert_equal [:STRING, :STRING], tokens.map(&:name)
          assert_equal ["a\uFEFFb", "c\uFEFFd"], tokens.map(&:value)
        end

        it "uses byte order marks to separate numbers from names" do
          tokens = subject.tokenize("1\uFEFFfield")
          assert_equal [:INT, :IDENTIFIER], tokens.map(&:name)
          assert_equal ["1", "field"], tokens.map(&:value)
        end

        it "returns no tokens for byte order marks alone" do
          assert_empty subject.tokenize("\uFEFF\uFEFF")
        end

        it "ends comments at CR, LF, and CRLF line terminators" do
          ["\r", "\n", "\r\n"].each do |newline|
            tokens = subject.tokenize("# leading#{newline}{ a # inline#{newline} b } # trailing")

            assert_equal [:LCURLY, :IDENTIFIER, :IDENTIFIER, :RCURLY], tokens.map(&:name)
            assert_equal ["{", "a", "b", "}"], tokens.map(&:value)
            assert_equal [[2, 1], [2, 3], [3, 2], [3, 4]], tokens.map { |token| [token.line, token.col] }
          end
        end

        it "reports positions after consecutive and mixed line terminators" do
          tokens = subject.tokenize("{\r\n\r\n  a\r\r\n b\n  c\r}\r")

          assert_equal [[1, 1], [3, 3], [5, 2], [6, 3], [7, 1]], tokens.map { |token| [token.line, token.col] }
        end

        ["#", "#\r", "#a#b"].each do |comment|
          it "returns no tokens for #{comment.inspect}" do
            assert_empty subject.tokenize(comment)
          end
        end

        it "force encodes to utf-8" do
          # string that will be invalid utf-8 once force encoded
          string = "vandflyver \xC5rhus".dup.force_encoding("ASCII-8BIT")
          assert_bad_unicode(string)
        end

        it "makes utf-8 arguments named type" do
          str = "{ a(type: 1) }"
          tokens = subject.tokenize(str)
          assert_equal Encoding::UTF_8, tokens[2].value.encoding
        end

        ["00", "01", "04", "-01", "01.2", "00e1", "1.", "1.e2", "1.0.1", "1e2.3", "1..."].each do |number|
          it "rejects invalid numeric token boundaries in #{number.inspect}" do
            assert_raises(GraphQL::ParseError) { subject.tokenize(number) }
          end
        end

        it "preserves valid numeric token boundaries" do
          tokens = subject.tokenize("0 -0 1-2 1.0-2.0 1e10 -1E-2 0.1e+2")
          assert_equal [:INT, :INT, :INT, :INT, :FLOAT, :FLOAT, :FLOAT, :FLOAT, :FLOAT], tokens.map(&:name)
          assert_equal ["0", "-0", "1", "-2", "1.0", "-2.0", "1e10", "-1E-2", "0.1e+2"], tokens.map(&:value)
        end

        it "allows ignored tokens to separate zero from another digit" do
          [" ", ",", "\t", "\n", "\r\n", "\uFEFF", "# comment\n"].each do |separator|
            tokens = subject.tokenize("0#{separator}1")
            assert_equal [:INT, :INT], tokens.map(&:name)
            assert_equal ["0", "1"], tokens.map(&:value)
          end
        end

        it "reports the location of an invalid number" do
          err = assert_raises(GraphQL::ParseError) { subject.tokenize("{\n  a(id: 01)\n}") }
          assert_equal 2, err.line
          assert_equal 9, err.col
        end

        it "allows escaped quotes in strings" do
          tokens = subject.tokenize('"a\\"b""c"')
          assert_equal 'a"b', tokens[0].value
          assert_equal 'c', tokens[1].value
        end

        it "handles escaped backslashes before escaped quotes" do
          tokens = subject.tokenize('text: "b\\\\", otherText: "a"')
          assert_equal ['text', ':', 'b\\', 'otherText', ':', 'a',], tokens.map(&:value)
        end

        it "rejects a string that isn't closed" do
          err = assert_raises(GraphQL::ParseError) { subject.tokenize("{\n  a(b: \"c)\n}") }
          assert_equal "Expected string or block string, but it was malformed", err.message
          assert_equal [2, 8], [err.line, err.col]
        end

        it "stops at an unclosed string without rescanning from each escaped quote" do
          str = "{ a(b: \"" + ("\\\"" * 20_000) + " }"
          err = assert_raises(GraphQL::ParseError) do
            Timeout.timeout(1) { subject.tokenize(str) }
          end
          assert_equal "Expected string or block string, but it was malformed", err.message
          assert_equal [1, 8], [err.line, err.col]
        end

        describe "block strings" do
          let(:query_string) { %|{ a(b: """\nc\n \\""" d\n""" """""e""""")}|}

          it "tokenizes them" do
            assert_equal "c\n \"\"\" d", tokens[5].value
            assert_equal "\"\"e\"\"", tokens[6].value
          end

          [
            ['  """a""" next', [[1, 3], [1, 11]]],
            ["  \"\"\"first\nb\"\"\" next", [[1, 3], [2, 6]]],
            ["  \"\"\"first\rb\"\"\" next", [[1, 3], [2, 6]]],
            ["  \"\"\"first\r\nb\"\"\" next", [[1, 3], [2, 6]]],
            ["\"\"\"first\n\n  second  \r\n  \"\"\" next", [[1, 1], [4, 7]]],
            ["\"\"\"first\nb\"\"\" \"\"\"c\nd\"\"\" next", [[1, 1], [2, 6], [3, 6]]],
          ].each do |query, positions|
            it "reports block string positions in #{query.inspect}" do
              tokens = subject.tokenize(query)

              assert_equal positions, tokens.map { |token| [token.line, token.col] }
            end
          end

          it "tokenizes 10 quote edge case correctly" do
            tokens = subject.tokenize('""""""""""')
            assert_equal '""', tokens[0].value # first 8 quotes are a valid block string """"""""
            assert_equal '', tokens[1].value # last 2 quotes are a valid string ""
          end

          it "tokenizes with nested single quote strings correctly" do
            tokens = subject.tokenize('"""{"x"}"""')
            assert_equal '{"x"}', tokens[0].value

            tokens = subject.tokenize('"""{"foo":"bar"}"""')
            assert_equal '{"foo":"bar"}', tokens[0].value
          end

          it "tokenizes empty block strings correctly" do
            empty_block_string = '""""""'
            tokens = subject.tokenize(empty_block_string)

            assert_equal '', tokens[0].value
          end

          it "tokenizes escaped backslashes at the end of blocks" do
            query_str = <<-GRAPHQL
text: """b\\\\""", otherText: "a"
GRAPHQL

            tokens = subject.tokenize(query_str)
            assert_equal ['text', ':', 'b\\\\', 'otherText', ':', 'a',], tokens.map(&:value)
          end

          it "tokenizes escaped triple quotes followed by a quote" do
            assert_equal [:STRING], subject.tokenize(%q{"""\""""""}).map(&:name)
            assert_equal [:LBRACKET, :STRING, :RBRACKET], subject.tokenize(%q{["""\"""", "x", """]}).map(&:name)
          end
        end

        it "unescapes escaped characters" do
          assert_equal "\" \\ / \b \f \n \r \t", subject.tokenize('"\\" \\\\ \\/ \\b \\f \\n \\r \\t"').first.to_s
        end

        it "unescapes escaped unicode characters" do
          assert_equal "\t", subject.tokenize('"\\u0009"').first.to_s
          assert_equal "\n", subject.tokenize('"\\u{A}"').first.to_s
          assert_equal "H", subject.tokenize('"\\u{48}"').first.to_s
          assert_equal "\t", subject.tokenize('"\\u{0009}"').first.to_s
          assert_equal "𐘑", subject.tokenize('"\\u{10611}"').first.to_s
          assert_equal "💩", subject.tokenize('"\\u{1F4A9}"').first.to_s
          assert_equal "💩", subject.tokenize('"\\uD83D\\uDCA9"').first.to_s
        end

        it "accepts the full range of unicode" do
          assert_equal "💩", subject.tokenize('"💩"').first.to_s
          assert_equal "⌱", subject.tokenize('"⌱"').first.to_s
          assert_equal "🂡\n🂢", subject.tokenize('"""🂡
    🂢"""').first.to_s
        end

        it "trims block strings with CR LF line endings and tab indentation" do
          assert_equal "Hello\nWorld", subject.tokenize(%Q{"""\r\n  Hello\r\n  World\r\n"""}).first.to_s
          assert_equal "Hello\nWorld", subject.tokenize(%Q{"""\n\tHello\n\tWorld\n"""}).first.to_s
        end

        it "doesn't accept unicode outside strings or comments" do
          assert_equal :UNKNOWN_CHAR, subject.tokenize('😘 ').first.name
        end

        it "rejects bad unicode, even when there's good unicode in the string" do
          assert_bad_unicode('"\\u0XXF \\u0009"', "Bad unicode escape in \"\\\\u0XXF \\\\u0009\"")
        end

        it "rejects bad unicode after many valid escapes without backtracking" do
          escapes = "\\u0041" * 2_000
          # Regexp.timeout was added in Ruby 3.2
          has_regexp_timeout = Regexp.respond_to?(:timeout=)
          if has_regexp_timeout
            previous_timeout = Regexp.timeout
            Regexp.timeout = 1.0
          end
          begin
            assert_bad_unicode("\"#{escapes}\\uZZZZ\"", "Bad unicode escape in \"#{escapes.gsub("\\", "\\\\\\\\")}\\\\uZZZZ\"")
          ensure
            if has_regexp_timeout
              Regexp.timeout = previous_timeout
            end
          end
        end

        it "unescapes surrogate pairs after many escapes" do
          assert_equal "A" * 100 + "😀", subject.tokenize("\"#{"\\u0041" * 100}\\uD83D\\uDE00\"").first.to_s
        end

        it "rejects truly invalid UTF-8 bytes" do
          error_filename = "spec/support/parser/filename_example_invalid_utf8.graphql"
          text = File.read(error_filename)
          assert_bad_unicode(text)
        end

        it "rejects unicode that's well-formed but results in invalidly-encoded strings" do
          # when the string here gets tokenized into an actual `:STRING`, it results in `valid_encoding?` being false for
          # the ruby string so application code usually blows up trying to manipulate it
          text1 = '"\\udc00\\udf2c"'
          assert_bad_unicode(text1, 'Bad unicode escape in "\\xED\\xB0\\x80\\xED\\xBC\\xAC"')
          text2 = '"\\u{dc00}\\u{df2c}"'
          assert_bad_unicode(text2, 'Bad unicode escape in "\\xED\\xB0\\x80\\xED\\xBC\\xAC"')
        end

        it "rejects unicode escapes outside the valid range" do
          assert_bad_unicode('"\\u{FFFFFFFF}"', 'Bad unicode escape in "\\\\u{FFFFFFFF}"')
          assert_bad_unicode('"\\u{FFFFFFFFFF}"', 'Bad unicode escape in "\\\\u{FFFFFFFFFF}"')
          assert_bad_unicode('"\\u{FFFFFFFF}\\uDC00"', 'Bad unicode escape in "\\\\u{FFFFFFFF}\\\\uDC00"')
        end

        it "counts string position properly" do
          tokens = subject.tokenize('{ a(b: "c")}')
          str_token = tokens[5]
          assert_equal :STRING, str_token.name
          assert_equal "c", str_token.value
          assert_equal 8, str_token.col
          assert_equal '(STRING "c" [1:8])', str_token.inspect
          rparen_token = tokens[6]
          assert_equal '(RPAREN ")" [1:11])', rparen_token.inspect
        end

        it "tokenizes block quotes with triple quotes correctly" do
          doc = <<-eos
"""

string with \\"""

"""
          eos
          tokens = subject.tokenize doc
          token = tokens.first
          assert_equal :STRING, token.name
          assert_equal 'string with """', token.value
        end

        it "counts block string line properly" do
          str = <<-GRAPHQL
          """
          Here is a
          multiline description
          """
          type Query {
            a: B
          }

          "Here's another description"

          type B {
            a: B
          }

          """
          And another
          multiline description
          """


          type C {
            a: B
          }
          GRAPHQL

          tokens = subject.tokenize(str)

          string_tok, type_keyword_tok, query_name_tok,
            _curly, _ident, _colon, _ident, _curly,
            string_tok_2, type_keyword_tok_2, b_name_tok,
            _curly, _ident, _colon, _ident, _curly,
            string_tok_3, type_keyword_tok_3, c_name_tok = tokens

          assert_equal 1, string_tok.line
          assert_equal 5, type_keyword_tok.line
          assert_equal 5, query_name_tok.line

          # Make sure it handles the empty spaces, too
          assert_equal 9, string_tok_2.line
          assert_equal 11, type_keyword_tok_2.line
          assert_equal 11, b_name_tok.line

          assert_equal 15, string_tok_3.line
          assert_equal 21, type_keyword_tok_3.line
          assert_equal 21, c_name_tok.line
        end

        it "halts after max_tokens" do
          query_type = Class.new(GraphQL::Schema::Object) do
            graphql_name "Query"
            field :x, Integer
          end
          parent_schema = Class.new(GraphQL::Schema) do
            query(query_type)
          end

          child_schema = Class.new(parent_schema) do
            max_query_string_tokens(5000)
          end

          assert_nil parent_schema.max_query_string_tokens
          assert_equal 5000, child_schema.max_query_string_tokens

          query_str = 3_000.times.map { |n| "query Q#{n} { __typename }" }.join("\n")
          assert_equal 15_000, subject.tokenize(query_str).size
          assert GraphQL.parse(query_str)
          result = child_schema.execute(query_str)
          assert_equal ["This query is too large to execute."], result["errors"].map { |e| e["message"] }

          result2 = parent_schema.execute(query_str)
          assert_equal ["An operation name is required"], result2["errors"].map { |e| e["message"] }

          query_str2 = "query C { __typename #{5000.times.map { |n| "# comment #{n}\n" }.join} }"
          result3 = child_schema.execute(query_str2)
          assert_equal ["This query is too large to execute."], result3["errors"].map { |e| e["message"] }

          result4 = parent_schema.execute(query_str2)
          assert_equal({ "__typename" => "Query" }, result4["data"])

          # Leading comments count toward the limit, including when they exactly exhaust it.
          [4999, 5000, 5001].each do |comment_count|
            query_str3 = "# comment\n" * comment_count + "{ __typename }"
            result5 = child_schema.execute(query_str3)
            assert_equal ["This query is too large to execute."], result5["errors"].map { |e| e["message"] }
          end
        end
      end
    end
  end
end
