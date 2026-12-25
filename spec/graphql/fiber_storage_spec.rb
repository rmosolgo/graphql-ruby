# frozen_string_literal: true
require "spec_helper"
require "objspace"
require "async" if RUBY_VERSION >= "3.2.0"

if RUBY_ENGINE == "ruby" && RUBY_VERSION >= "3.2.0"
  describe "Fiber storage inherited by threads started during a query" do
    class FiberStorageSchema < GraphQL::Schema
      INSPECT_STORAGE = proc do
        Thread.current[:finished_query].pop
        {
          operation_name: GraphQL::Current.operation_name,
          dataloader_source: GraphQL::Current.dataloader_source,
          storage: Fiber.current.storage,
        }
      end

      def self.start_thread(context)
        thread = Thread.new(&INSPECT_STORAGE)
        thread[:finished_query] = context[:finished_query]
        context[:threads] << thread
      end

      class ThreadSource < GraphQL::Dataloader::Source
        def initialize(context)
          @context = context
        end

        def fetch(keys)
          FiberStorageSchema.start_thread(@context)
          keys
        end
      end

      class Query < GraphQL::Schema::Object
        field :from_field, Integer, resolve_static: true
        field :from_source, Integer, resolve_static: true

        def self.from_field(context)
          FiberStorageSchema.start_thread(context)
          1
        end

        def from_field
          self.class.from_field(context)
        end

        def self.from_source(context)
          context.dataload(ThreadSource, context, 1)
        end

        def from_source
          self.class.from_source(context)
        end
      end

      query(Query)
      use GraphQL::Dataloader
      use GraphQL::Execution::Next
    end

    class AsyncFiberStorageSchema < FiberStorageSchema
      use GraphQL::Dataloader::AsyncDataloader
    end

    class FiberStorageNotifications < GraphQL::Tracing::NotificationsTrace::Adapter
      def instrument(_keyword, _payload)
        yield
      end

      class Event < GraphQL::Tracing::NotificationsTrace::Adapter::Event
        def start; end

        def finish; end
      end
    end

    module FiberStorageStatsd
      def self.time(_name)
        yield
      end

      def self.timing(*); end
    end

    class NotificationsFiberStorageSchema < FiberStorageSchema
      use GraphQL::Dataloader
      trace_with GraphQL::Tracing::NotificationsTrace, engine: FiberStorageNotifications
    end

    class MonitorFiberStorageSchema < FiberStorageSchema
      use GraphQL::Dataloader
      trace_with GraphQL::Tracing::StatsdTrace, statsd: FiberStorageStatsd
    end

    def reachable_query?(root)
      seen = { Fiber.current => true }.compare_by_identity
      pending = [root]
      while (object = pending.pop)
        next if object.is_a?(Module) || object.is_a?(Thread) || seen[object]
        return true if object.is_a?(GraphQL::Query)
        seen[object] = true
        (ObjectSpace.reachable_objects_from(object) || []).each do |child|
          pending << child unless child.is_a?(ObjectSpace::InternalObjectWrapper)
        end
      end
      false
    end

    [FiberStorageSchema, AsyncFiberStorageSchema, NotificationsFiberStorageSchema, MonitorFiberStorageSchema].each do |schema|
      [:execute, :execute_next].each do |execute_method|
        ["fromField", "fromSource"].each do |field_name|
          it "doesn't retain the query with #{schema}.#{execute_method} and #{field_name}" do
            finished_query = Queue.new
            context = { threads: [], finished_query: finished_query }
            result = schema.public_send(execute_method, "query StartThread { #{field_name} }", context: context)
            assert_equal({ "data" => { field_name => 1 } }, result.to_h)
            assert_equal 1, context[:threads].size

            finished_query << true
            thread_state = context[:threads].first.value
            assert_nil thread_state[:operation_name]
            assert_nil thread_state[:dataloader_source]
            refute reachable_query?(thread_state[:storage]), "Expected thread storage not to reference the query"
          end
        end
      end
    end

    it "exposes the query to the thread while the query is running" do
      operation_name = nil
      schema = Class.new(GraphQL::Schema) do
        query_type = Class.new(GraphQL::Schema::Object) do
          graphql_name "Query"
          field :current_name, String, resolve_static: true
          define_singleton_method(:current_name) { |_context| operation_name = Thread.new { GraphQL::Current.operation_name }.value }
          define_method(:current_name) { self.class.current_name(context) }
        end
        query(query_type)
        use GraphQL::Dataloader
      end
      schema.execute("query DuringThread { currentName }")
      assert_equal "DuringThread", operation_name
    end
  end
end
