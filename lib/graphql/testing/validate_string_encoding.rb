# frozen_string_literal: true
#--
# typed: true
require "graphql"

module GraphQL
  module Testing
    # Require "graphql/testing/validate_string_encoding" in development or test
    # to check String results for every schema in this process.
    module ValidateStringEncoding
      def coerce_result(value, ctx)
        str = value.to_s
        if str.valid_encoding?
          super(str, ctx)
        else
          ctx.schema.type_error(GraphQL::StringEncodingError.new(str, context: ctx), ctx)
        end
      end
    end
  end

  Types::String.singleton_class.prepend(Testing::ValidateStringEncoding)
end
