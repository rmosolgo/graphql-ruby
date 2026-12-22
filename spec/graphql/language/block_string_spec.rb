# frozen_string_literal: true
require "spec_helper"

describe GraphQL::Language::BlockString do
  describe "trimming whitespace" do
    def trim_whitespace(str)
      GraphQL::Language::BlockString.trim_whitespace(str)
    end

    it "matches the examples in graphql-js" do
      # these are taken from:
      # https://github.com/graphql/graphql-js/blob/36ec0e9d34666362ff0e2b2b18edeb98e3c9abee/src/language/__tests__/blockStringValue-test.js#L12
      # A set of [before, after] pairs:
      examples = [
        [
          # Removes common whitespace:
          "
          Hello,
            World!

          Yours,
            GraphQL.
          ",
          "Hello,\n  World!\n\nYours,\n  GraphQL."
        ],
        [
          # Removes leading and trailing newlines:
          "

          Hello,
            World!

          Yours,
            GraphQL.

          ",
          "Hello,\n  World!\n\nYours,\n  GraphQL."
        ],
        [
          # Removes blank lines (with whitespace _and_ newlines:)
          "\n    \n
          Hello,
            World!

          Yours,
            GraphQL.

          \n     \n",
          "Hello,\n  World!\n\nYours,\n  GraphQL."
        ],
        [
          # Retains indentation from the first line
          "    Hello,\n      World!\n\n    Yours,\n      GraphQL.",
          "    Hello,\n  World!\n\nYours,\n  GraphQL.",
        ],
        [
          # Doesn't alter trailing spaces
          "\n    \n    Hello,     \n      World!   \n\n    Yours,     \n      GraphQL.  ",
          "Hello,     \n  World!   \n\nYours,     \n  GraphQL.  ",

        ],
        [
          # Doesn't crash when the string is only a newline
          "\n",
          ""
        ],
        [
          # Removes long blank lines
          "  \n                                     \n
          Hello,
            World!

          Yours,
            GraphQL.

          \n                                        \n",
          "Hello,\n  World!\n\nYours,\n  GraphQL."
        ]
      ]

      examples.each_with_index do |(before, after), idx|
        transformed_str = trim_whitespace(before)
        assert_equal(after, transformed_str, "Example ##{idx + 1}")
      end
    end

    it "splits lines on any line terminator and removes tab indentation" do
      assert_equal "Hello\nWorld", trim_whitespace("\r\n  Hello\r\n  World\r\n")
      assert_equal "Hello\nWorld", trim_whitespace("\r  Hello\r  World\r")
      assert_equal "Hello\n World", trim_whitespace("\n\tHello\n\t World\n")
      assert_equal "Hello\nWorld", trim_whitespace("\n \tHello\n\t World\n")
      assert_equal "", trim_whitespace("\t")
    end
  end

  describe "printing" do
    def print_block_string(str, indent: "")
      GraphQL::Language::BlockString.print(str, indent: indent)
    end

    # This line is long enough that it used to be wrapped by `print`
    json_line = %|{"message": "This is a long JSON string value that the schema printer used to wrap in the middle of the string, which made the JSON invalid", "count": 1}|
    description = "Example request body:\n\n```json\n#{json_line}\n```"

    it "doesn't add line breaks to long lines" do
      assert_equal(
        "\"\"\"\nExample request body:\n\n```json\n#{json_line}\n```\n\"\"\"\n",
        print_block_string(description)
      )
    end

    it "doesn't add line breaks to long lines when indented" do
      assert_equal(
        "  \"\"\"\n  Example request body:\n\n  ```json\n  #{json_line}\n  ```\n  \"\"\"\n",
        print_block_string(description, indent: "  ")
      )
    end

    it "prints single-line strings on one line" do
      assert_equal "\"\"\"\nHello, World!\n\"\"\"\n", print_block_string("Hello, World!")
      assert_equal "  \"\"\"\n  Hello, World!\n  \"\"\"\n", print_block_string("Hello, World!", indent: "  ")
    end
  end
end
