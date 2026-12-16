# frozen_string_literal: true
#--
# typed: true

module GraphQL
  class Schema
    # This class can be extended to create fields on your subscription root.
    #
    # It provides hooks for the different parts of the subscription lifecycle:
    #
    # - `#authorized?`: called before initial subscription and subsequent updates
    # - `#subscribe`: called for the initial subscription
    # - `#update`: called for subsequent update
    #
    # Also, `#unsubscribe` terminates the subscription.
    class Subscription < GraphQL::Schema::Resolver
      extend GraphQL::Schema::Resolver::HasPayloadType
      extend GraphQL::Schema::Member::HasFields
      NO_UPDATE = :no_update
      null false

      def initialize(object:, context:, field:) # :nodoc:
        super
        # Figure out whether this is an update or an initial subscription
        @mode = context.query.subscription_update? ? :update : :subscribe
        @subscription_written = false
        @original_arguments = nil
        if (subs_ns = context.namespace(:subscriptions)) &&
          (sub_insts = subs_ns[:subscriptions])
          sub_insts[context.current_path] = self
        end
      end

      def call_resolve(args_hash) # :nodoc:
        if @field_resolve_step.nil?
          super
        else
          context.namespace(:subscriptions)[:update_event] = event
          result = nil
          unsubscribed = true
          unsubscribed_result = nil
          begin
            result = super
            unsubscribed = false
          rescue EarlyUnsubscribe => err
            unsubscribed_result = err.unsubscribed_result
          end


          if unsubscribed
            if unsubscribed_result
              context.namespace(:subscriptions)[:final_update] = true
              unsubscribed_result
            else
              context.skip
            end
          else
            result
          end
        end
      end

      def resolve_with_support(**args) # :nodoc:
        @original_arguments = args # before `loads:` have been run
        result = nil
        unsubscribed = true
        unsubscribed_result = nil
        begin
          result = super
          unsubscribed = false
        rescue EarlyUnsubscribe => err
          unsubscribed_result = err.unsubscribed_result
        end


        if unsubscribed
          if unsubscribed_result
            context.namespace(:subscriptions)[:final_update] = true
            unsubscribed_result
          else
            context.skip
          end
        else
          result
        end
      end

      # Implement the [resolve](rdoc-ref:#resolve) API.
      # You can implement this if you want code to run for _both_ the initial subscription
      # and for later updates. Or, implement [subscribe](rdoc-ref:#subscribe) and [update](rdoc-ref:#update)
      def resolve(**args)
        # Dispatch based on `@mode`, which will raise a `NoMethodError` if we ever
        # have an unexpected `@mode`
        public_send("resolve_#{@mode}", **args)
      end

      # Wrap the user-defined `#subscribe` hook
      def resolve_subscribe(**args) # :nodoc:
        ret_val = !args.empty? ? subscribe(**args) : subscribe
        if ret_val == :no_response
          context.skip
        else
          ret_val
        end
      end

      # The default implementation returns nothing on subscribe.
      # Override it to return an object or
      # `:no_response` to (explicitly) return nothing.
      def subscribe(args = {})
        :no_response
      end

      # Wrap the user-provided `#update` hook
      def resolve_update(**args) # :nodoc:
        ret_val = !args.empty? ? update(**args) : update
        if ret_val == NO_UPDATE
          context.namespace(:subscriptions)[:no_update] = true
          context.skip
        else
          ret_val
        end
      end

      # The default implementation returns the root object.
      # Override it to return [NO_UPDATE](rdoc-ref:NO_UPDATE) if you want to
      # skip updates sometimes. Or override it to return a different object.
      def update(args = {})
        object
      end

      # If an argument is flagged with `loads:` and no object is found for it,
      # remove this subscription (assuming that the object was deleted in the meantime,
      # or that it became inaccessible).
      def load_application_object_failed(err)
        if @mode == :update
          unsubscribe
        end
        super
      end

      # Call this to halt execution and remove this subscription from the system
      #
      # **Parameters**
      #
      # - `update_value` (`Object`) — if present, deliver this update before unsubscribing
      #
      # **Returns**
      #
      # - `void`
      #
      # :call-seq:
      #   unsubscribe(Object update_value) -> void
      def unsubscribe(update_value = nil)
        context.namespace(:subscriptions)[:unsubscribed] = true
        err = EarlyUnsubscribe.new
        err.unsubscribed_result = update_value
        raise err
      end

      class EarlyUnsubscribe < GraphQL::RuntimeError
        attr_accessor :unsubscribed_result
      end

      # Call this method to provide a new subscription_scope; OR
      # call it without an argument to get the subscription_scope
      #
      # **Parameters**
      #
      # - `new_scope` (`Symbol`)
      # - `optional` (`Boolean`) — If true, then don't require `scope:` to be provided to updates to this subscription.
      #
      # **Returns**
      #
      # - `Symbol`
      #
      # :call-seq:
      #   subscription_scope(Symbol new_scope, bool optional:) -> Symbol
      def self.subscription_scope(new_scope = NOT_CONFIGURED, optional: false)
        if new_scope != NOT_CONFIGURED
          @subscription_scope = new_scope
          @subscription_scope_optional = optional
        elsif defined?(@subscription_scope)
          @subscription_scope
        else
          find_inherited_value(:subscription_scope)
        end
      end

      def self.subscription_scope_optional?
        if defined?(@subscription_scope_optional)
          @subscription_scope_optional
        else
          find_inherited_value(:subscription_scope_optional, false)
        end
      end

      # This is called during initial subscription to get a "name" for this subscription.
      # Later, when `.trigger` is called, this will be called again to build another "name".
      # Any subscribers with matching topic will begin the update flow.
      #
      # The default implementation creates a string using the field name, subscription scope, and argument keys and values.
      # In that implementation, only `.trigger` calls with _exact matches_ result in updates to subscribers.
      #
      # To preserve argument boundaries when values contain colons, opt in on a subscription class:
      #
      # ```ruby
      # def self.topic_for(arguments:, field:, scope:)
      #   GraphQL::Subscriptions::Serialize.dump_topic([scope, field.graphql_name, arguments])
      # end
      # ```
      #
      # Changing the format requires re-registering stored subscriptions for that field.
      # Registration and trigger processes must use the same format.
      #
      # To implement a filtered stream-type subscription flow, override this method to return a string with field name and subscription scope.
      # Then, implement [update](rdoc-ref:#update) to compare its arguments to the current `object` and return [NO_UPDATE](rdoc-ref:NO_UPDATE) when an
      # update should be filtered out.
      #
      # See [update](rdoc-ref:#update) for how to skip updates when an event comes with a matching topic.
      #
      # **Parameters**
      #
      # - `arguments` (`Hash<String => Object>`) — The arguments for this topic, in GraphQL-style (camelized strings)
      # - `field` (`GraphQL::Schema::Field`)
      # - `scope` (`Object, nil`) — A value corresponding to `.trigger(... scope:)` (for updates) or the `subscription_scope` found in `context` (for initial subscriptions).
      #
      # **Returns**
      #
      # - `String` — An identifier corresponding to a stream of updates
      #
      # :call-seq:
      #   topic_for(Hash[String, Object] arguments:, GraphQL::Schema::Field field:, Object | nil scope:) -> String
      def self.topic_for(arguments:, field:, scope:)
        Subscriptions::Serialize.dump_recursive([scope, field.graphql_name, arguments])
      end

      # Calls through to `schema.subscriptions` to register this subscription with the backend.
      # This is automatically called by GraphQL-Ruby after a query finishes successfully,
      # but if you need to commit the subscription during `#subscribe`, you can call it there.
      # (This method also sets a flag showing that this subscription was already written.)
      #
      # If you call this method yourself, you may also need to [unsubscribe](rdoc-ref:#unsubscribe)
      # or call `subscriptions.delete_subscription` to clean up the database if the query crashes with an error
      # later in execution.
      #
      # **Returns**
      #
      # - `void`
      #
      # :call-seq:
      #   write_subscription() -> void
      def write_subscription
        if subscription_written?
          raise GraphQL::Error, "`write_subscription` was called but `#{self.class}#subscription_written?` is already true. Remove a call to `write subscription`."
        else
          @subscription_written = true
          context.schema.subscriptions.write_subscription(context.query, [event])
        end
        nil
      end

      # **Returns**
      #
      # - `Boolean` — `true` if [write subscription](rdoc-ref:#write_subscription) was called already
      #
      # :call-seq:
      #   subscription_written?() -> bool
      def subscription_written?
        @subscription_written
      end

      # **Returns**
      #
      # - `Subscriptions::Event` — This object is used as a representation of this subscription for the backend
      #
      # :call-seq:
      #   event() -> Subscriptions::Event
      def event
        @event ||= begin
          if @original_arguments.nil? && @field_resolve_step
            @original_arguments, _errors = @field_resolve_step.arguments_without_loads
          end

          Subscriptions::Event.new(
            name: field.name,
            arguments: @original_arguments,
            context: context,
            field: field,
          )
        end
      end
    end
  end
end
