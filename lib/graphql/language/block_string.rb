# frozen_string_literal: true
#--
# typed: strict
module GraphQL
  module Language
    module BlockString
      # Remove leading and trailing whitespace from a block string.
      # See "Block Strings" in https://github.com/facebook/graphql/blob/master/spec/Section%202%20--%20Language.md
      #: (String str) -> String
      def self.trim_whitespace(str)
        str = str.gsub('\"""', '"""') if str.include?('\"""')
        # Early return for the most common cases:
        if str == ""
          return "".dup
        elsif !(has_newline = str.include?("\n") || str.include?("\r")) && !(str.start_with?(" ", "\t"))
          return str
        end

        lines = has_newline ? str.split(str.include?("\r") ? /\r\n|[\r\n]/ : "\n") : [str]
        common_indent = nil #: Integer?

        # find the common whitespace
        lines.each_with_index do |line, idx|
          if idx == 0
            next
          end
          line_length = line.size
          leading = 0
          while leading < line_length && ((byte = line.getbyte(leading)) == 32 || byte == 9)
            leading += 1
          end
          if leading < line_length && (common_indent.nil? || leading < common_indent)
            common_indent = leading
          end
        end

        # Remove the common whitespace
        if common_indent && common_indent > 0
          lines.each_with_index do |line, idx|
            if idx == 0
              next
            else
              line[0, common_indent] = ""
            end
          end
        end

        # Remove leading & trailing blank lines
        while (first_line = lines.first) && contains_only_whitespace?(first_line)
          lines.shift
        end
        while (last_line = lines.last) && contains_only_whitespace?(last_line)
          lines.pop
        end

        # Rebuild the string
        lines.size > 1 ? lines.join("\n") : (lines.first || "".dup)
      end

      # Print a block string, preserving the line breaks (and lack of line breaks)
      # in `str`. Lines are never wrapped: adding line breaks to a description
      # would change its contents (for example, it could break a JSON string inside
      # a Markdown code block).
      #: (String str, ?indent: String) -> String
      def self.print(str, indent: '')
        str = str.gsub('"""', '\"""') if str.include?('"""')
        block_str = "".dup
        triple_quotes = "\"\"\"\n"
        block_str << indent
        block_str << triple_quotes

        if str.include?("\n")
          str.split("\n") do |line|
            if line == ''
              block_str << "\n"
            else
              block_str << indent
              block_str << line
              block_str << "\n"
            end
          end
        else
          block_str << indent
          block_str << str
          block_str << "\n"
        end

        block_str << indent
        block_str << triple_quotes
      end

      private

      #: (String line) -> bool
      def self.contains_only_whitespace?(line)
        line.match?(/^\s*$/)
      end
    end
  end
end
