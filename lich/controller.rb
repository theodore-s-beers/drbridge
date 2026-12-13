# frozen_string_literal: true

require_relative "../lib/request"

module DRBridge
  class Controller
    module Unconfigured
      BUSY = %w[go2].freeze
      WRAPPERS = [].freeze
    end

    def initialize(scripts, adapter, directory, character)
      @scripts = scripts
      @adapter = adapter
      @dispatcher = adapter::DISPATCHER.downcase if adapter
      @activities = adapter && character == adapter::CHARACTER ? adapter::ACTIVITIES : Unconfigured
      @directory = directory
    end

    def routes
      training!
      @activities::ROUTES.keys
    end

    def call(words)
      action, *args = Request.validate(words)
      result = case action
               when "train"
                 train(args.join(" ").downcase)
               when "run"
                 launch(args.first.downcase, args.drop(1).join(" "))
               when "pause", "resume", "stop"
                 control(action, args.first)
               else
                 raise Error, "Unsupported script action"
               end

      result.merge(action: action)
    end

    private

    def running
      @scripts.running.reject { |s| s.name.start_with?("drbridge") }
    end

    def idle!
      busy = running.select { |s| s.name == @dispatcher || @activities::BUSY.include?(s.name) }
      raise Error, "Already active: #{busy.map(&:name).join(", ")}" unless busy.empty?
    end

    def training!
      raise Error, "Training integration is not installed" unless @adapter
      raise Error, "Training is unavailable for this character" if @activities == Unconfigured
    end

    def train(route)
      training!

      resolved = @activities.resolve(route)
      raise Error, "Unknown training route. Use dr routes." unless resolved

      idle!
      # Keep the normal dispatcher's health checks, goals and independent worker.
      dispatcher = @scripts.start(@dispatcher, route)
      raise Error, "Training dispatcher failed to start" unless dispatcher
      unless dispatcher.join(2)
        return { script: dispatcher.name, status: "dispatching", route: route }
      end

      worker = resolved.split.first
      unless running.any? { |s| s.name == worker }
        raise Error, "No training worker remained active. Check the goal, health and Profanity output."
      end

      { script: worker, status: "running", route: route }
    end

    def launch(name, args)
      # Lich normally accepts a prefix. Require an exact installed script.
      files = Dir.glob(File.join(@directory, "{,custom/,custom/*/}*.{lic,cmd,wiz}{,.gz,.Z}"))
      file = files.find { |path| File.basename(path).sub(/\.(lic|cmd|wiz)(\.(gz|Z))?\z/i, "").casecmp?(name) }
      raise Error, "No installed script with that exact name" unless file
      raise Error, "#{name} is already active" if running.any? { |s| s.name.casecmp?(name) }

      idle! if @activities::BUSY.include?(name)
      if name == @dispatcher
        training!
        return train(args.downcase) if @activities.resolve(args.downcase)
      end

      worker = @scripts.start(name, args)
      raise Error, "Lich could not start #{name}" unless worker

      { script: worker.name, status: "started" }
    end

    def control(action, name)
      live = running
      wrappers = live.select { |s| @activities::WRAPPERS.include?(s.name) }
      matches = name ? live.select { |s| s.name.casecmp?(name) } : wrappers
      raise Error, "No matching active script. Check dr scripts." if matches.empty?
      raise Error, "Ambiguous selection. Specify one unique script name." unless matches.one?

      worker = matches.first
      raise Error, "Already stopping" if worker.stopping?
      if wrappers.any? { |root| root != worker && tree(root).include?(worker) }
        raise Error, "Control the training wrapper with dr stop, dr pause or dr resume."
      end

      members = tree(worker)
      status = case action
               when "pause"
                 members.each { |s| s.pause unless s.paused? }
                 "paused"
               when "resume"
                 resume(members)
                 "resumed"
               when "stop"
                 if wrappers.include?(worker)
                   raise Error,
                         "Worker not ready for cleanup. Check dr scripts." unless @activities.request_stop(worker)

                   resume(members)
                 else
                   worker.kill
                 end

                 worker.join(1) ? "stopped" : "stop requested"
               end

      { script: worker.name, status: status }
    end

    def tree(worker)
      [worker] + worker.child_scripts.flat_map { |child| tree(child) }
    end

    def resume(members)
      members.reverse_each { |s| s.unpause if s.paused? }
    end
  end
end
