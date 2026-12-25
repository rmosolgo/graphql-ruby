# frozen_string_literal: true
require "spec_helper"

if RUBY_ENGINE == "ruby"
  describe "Memory held by GraphQL::Execution::Next between sibling fields" do
    class NextMemorySchema < GraphQL::Schema
      RECORDS_COUNT = 1_000

      class Record
        attr_reader :name

        def initialize(name)
          @name = name
        end
      end

      class RecordType < GraphQL::Schema::Object
        field :name, String
      end

      class LiveRecordsSource < GraphQL::Dataloader::Source
        def fetch(keys)
          GC.start
          count = ObjectSpace.each_object(Record).count
          keys.map { count }
        end
      end

      class Probe < GraphQL::Schema::Object
        field :live_records, Integer, resolve_batch: true

        def self.live_records(objects, context)
          context.dataload_all(LiveRecordsSource, objects)
        end
      end

      class Query < GraphQL::Schema::Object
        field :records, [RecordType], resolve_static: true
        field :probe, Probe, resolve_static: true

        def self.records(_context)
          Array.new(RECORDS_COUNT) { |index| Record.new(index.to_s) }
        end

        def self.probe(_context)
          :probe
        end
      end

      query(Query)
      use GraphQL::Dataloader
      use GraphQL::Execution::Next
    end

    it "releases a finished field's objects while a later field is loading" do
      result = NextMemorySchema.execute_next("{ records { name } probe { liveRecords } }")
      assert_nil result["errors"]
      assert_equal NextMemorySchema::RECORDS_COUNT, result["data"]["records"].size
      assert_operator result["data"]["probe"]["liveRecords"], :<, NextMemorySchema::RECORDS_COUNT / 10
    end
  end
end
