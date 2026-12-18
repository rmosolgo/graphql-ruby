# frozen_string_literal: true
require "spec_helper"

if Fiber.respond_to?(:scheduler) # Ruby 3+
  describe "GraphQL::Dataloader::NonblockingDataloader" do
    class NonblockingSchema < GraphQL::Schema
      class SleepSource < GraphQL::Dataloader::Source
        def fetch(keys)
          max_sleep = keys.max
          # t1 = Time.now
          # puts "----- SleepSource => #{max_sleep} "
          sleep(max_sleep)
          # puts "----- SleepSource done #{max_sleep} after #{Time.now - t1}"
          keys.map { |_k| max_sleep }
        end
      end

      class WaitForSource < GraphQL::Dataloader::Source
        def initialize(tag)
          @tag = tag
        end

        def fetch(waits)
          max_wait = waits.max
          # puts "[#{Time.now.to_f}] Waiting #{max_wait} for #{@tag}"
          `sleep #{max_wait}`
          # puts "[#{Time.now.to_f}] Finished for #{@tag}"
          waits.map { |_w| @tag }
        end
      end

      class Sleeper < GraphQL::Schema::Object
        field :sleeper, Sleeper, null: false, resolver_method: :sleep, resolve_static: :sleep do
          argument :duration, Float
        end

        def self.sleep(context, duration:)
          Kernel.sleep(duration)
          duration
        end

        def sleep(duration:)
          self.class.sleep(context, duration: duration)
        end

        field :duration, Float, null: false, resolve_each: true
        def self.duration(object, context); object; end

        def duration; self.class.duration(object, context); end
      end

      class Waiter < GraphQL::Schema::Object
        field :wait_for, Waiter, null: false, resolve_batch: true do
          argument :tag, String
          argument :wait, Float
        end

        def self.wait_for(objects, context, tag:, wait:)
          context.dataload_all(WaitForSource, tag, Array.new(objects.size, wait))
        end

        def wait_for(tag:, wait:)
          dataloader.with(WaitForSource, tag).load(wait)
        end

        field :tag, String, null: false, resolve_each: true
        def self.tag(object, context)
          object
        end

        def tag
          self.class.tag(object, context)
        end
      end

      class Query < GraphQL::Schema::Object
        field :sleep, Float, null: false, resolve_static: true do
          argument :duration, Float
        end

        field :sleeper, Sleeper, null: false, resolver_method: :sleep, resolve_static: :sleep do
          argument :duration, Float
        end

        def self.sleep(context, duration:)
          Kernel.sleep(duration)
          duration
        end

        def sleep(duration:)
          self.class.sleep(context, duration: duration)
        end

        field :wait_for, Waiter, null: false, resolve_batch: true do
          argument :tag, String
          argument :wait, Float
        end

        def self.wait_for(objects, context, tag:, wait:)
          context.dataload_all(WaitForSource, tag, Array.new(objects.size, wait))
        end


        def wait_for(tag:, wait:)
          dataloader.with(WaitForSource, tag).load(wait)
        end
      end

      query(Query)
      use GraphQL::Dataloader, nonblocking: true
    end

    def with_scheduler
      Fiber.set_scheduler(scheduler_class.new)
      yield
    ensure
      Fiber.set_scheduler(nil)
    end

    module NonblockingDataloaderAssertions
      def self.included(child_class)
        child_class.class_eval do

          it "runs IO in parallel by default" do
            dataloader = GraphQL::Dataloader.new(nonblocking: true)
            results = {}
            dataloader.append_job { sleep(0.05); results[:a] = 1 }
            dataloader.append_job { sleep(0.1); results[:b] = 2 }
            dataloader.append_job { sleep(0.15); results[:c] = 3 }

            assert_equal({}, results, "Nothing ran yet")
            started_at = Time.now
            with_scheduler { dataloader.run }
            ended_at = Time.now

            assert_equal({ a: 1, b: 2, c: 3 }, results, "All the jobs ran")
            assert_in_delta 0.15, ended_at - started_at, 0.06, "IO ran in parallel"
          end

          it "works with sources" do
            dataloader = GraphQL::Dataloader.new(nonblocking: true)
            r1 = dataloader.with(NonblockingSchema::SleepSource).request(0.05)
            r2 = dataloader.with(NonblockingSchema::SleepSource).request(0.1)
            r3 = dataloader.with(NonblockingSchema::SleepSource).request(0.15)

            v1 = nil
            dataloader.append_job {
              v1 = r1.load
            }
            started_at = Time.now
            with_scheduler { dataloader.run }
            ended_at = Time.now
            assert_equal 0.15, v1
            started_at_2 = Time.now
            # These should take no time at all since they're already resolved
            v2 = r2.load
            v3 = r3.load
            ended_at_2 = Time.now

            assert_equal 0.15, v2
            assert_equal 0.15, v3
            assert_in_delta 0.0, started_at_2 - ended_at_2, 0.06, "Already-loaded values returned instantly"

            assert_in_delta 0.15, ended_at - started_at, 0.06, "IO ran in parallel"
          end

          it "works with GraphQL" do
            started_at = Time.now
            res = with_scheduler {
              NonblockingSchema.execute("{ s1: sleep(duration: 0.05) s2: sleep(duration: 0.1) s3: sleep(duration: 0.15) }")
            }
            ended_at = Time.now
            assert_equal({"s1"=>0.05, "s2"=>0.1, "s3"=>0.15}, res["data"])
            assert_in_delta 0.15, ended_at - started_at, 0.06, "IO ran in parallel"
          end

          it "nested fields don't wait for slower higher-level fields" do
            query_str = <<-GRAPHQL
            {
              s1: sleeper(duration: 0.05) {
                sleeper(duration: 0.05) {
                  sleeper(duration: 0.05) {
                    duration
                  }
                }
              }
              s2: sleeper(duration: 0.1) {
                sleeper(duration: 0.05) {
                  duration
                }
              }
              s3: sleeper(duration: 0.15) {
                duration
              }
            }
            GRAPHQL
            query = GraphQL::Query.new(NonblockingSchema, query_str)
            assert query.valid?

            started_at = Time.now
            res = with_scheduler {
              query.result
            }
            ended_at = Time.now

            expected_data = {
              "s1" => { "sleeper" => { "sleeper" => { "duration" => 0.05 } } },
              "s2" => { "sleeper" => { "duration" => 0.05 } },
              "s3" => { "duration" => 0.15 }
            }
            assert_graphql_equal expected_data, res["data"]
            assert_in_delta 0.15, ended_at - started_at, 0.06, "Fields ran without any waiting"
          end

          it "runs dataloaders in parallel across branches" do
            query_str = <<-GRAPHQL
            {
              w1: waitFor(tag: "a", wait: 0.1) {
                waitFor(tag: "b", wait: 0.1) {
                  waitFor(tag: "c", wait: 0.1) {
                    tag
                  }
                }
              }
              # After the first, these are returned eagerly from cache
              w2: waitFor(tag: "a", wait: 0.1) {
                waitFor(tag: "a", wait: 0.1) {
                  waitFor(tag: "a", wait: 0.1) {
                    tag
                  }
                }
              }
              w3: waitFor(tag: "a", wait: 0.1) {
                waitFor(tag: "b", wait: 0.1) {
                  waitFor(tag: "d", wait: 0.1) {
                    tag
                  }
                }
              }
              w4: waitFor(tag: "e", wait: 0.3) {
                tag
              }
            }
            GRAPHQL
            started_at = Time.now
            res = with_scheduler do
              NonblockingSchema.execute(query_str)
            end
            ended_at = Time.now

            expected_data = {
              "w1" => { "waitFor" => { "waitFor" => { "tag" => "c" } } },
              "w2" => { "waitFor" => { "waitFor" => { "tag" => "a" } } },
              "w3" => { "waitFor" => { "waitFor" => { "tag" => "d" } } },
              "w4" => { "tag" => "e" }
            }
            assert_graphql_equal expected_data, res["data"]
            # We've basically got two options here:
            # - Put all jobs in the same queue (fields and sources), but then you don't get predictable batching.
            # - Work one-layer-at-a-time, but then layers can get stuck behind one another. That's what's implemented here.
            assert_in_delta 0.5, ended_at - started_at, 0.25, "Sources were executed in parallel"
          end
        end
      end
    end


    describe "With the toy scheduler from Ruby's tests" do
      let(:scheduler_class) { ::DummyScheduler }
      include NonblockingDataloaderAssertions
    end
  end
end
