# frozen_string_literal: true
#--
# typed: true
require "graphql"

module GraphQL
  module Testing
    # Require "graphql/testing/validate_numeric_results" in development or test
    # to check Int and Float results for every schema in this process.
    #--
    # @requires_ancestor: Kernel
    module ValidateIntResult
      def coerce_result(value, ctx)
        int = value.is_a?(::String) ? Integer(value, 10, exception: false) : Integer(value, exception: false) #: Integer?
        if int.nil? || (value.is_a?(Numeric) && int != value)
          raise GraphQL::Error, "Could not coerce #{value.inspect} to Int without losing information"
        end
        super(int, ctx)
      end
    end

    #--
    # @requires_ancestor: Kernel
    module ValidateFloatResult
      def coerce_result(value, ctx)
        float = Float(value, exception: false) #: Float?
        if float.nil? || (value.is_a?(::String) && float != value.to_f)
          raise GraphQL::Error, "Could not coerce #{value.inspect} to Float"
        end
        super(float, ctx)
      end
    end
  end

  Types::Int.singleton_class.prepend(Testing::ValidateIntResult)
  Types::Float.singleton_class.prepend(Testing::ValidateFloatResult)
end
