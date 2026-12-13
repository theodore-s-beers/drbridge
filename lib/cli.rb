# frozen_string_literal: true

require_relative "client"
require_relative "skills"
require_relative "hunt"
require_relative "watch"
require_relative "workflows"
require_relative "reports"

module DRBridge
  module CLI
    class Incomplete < Error
    end

    HELP = <<~TEXT
      dr [status|location|health|scripts|skills [SKILL ...]]
      dr doctor                         Check installation and cached Lich state
      dr routes                         List locally configured training routes
      dr train ROUTE [lock]             Use the local training dispatcher
      dr run SCRIPT [ARGS...]           Start an installed Lich script
      dr pause|resume|stop [SCRIPT]     Default to the active training wrapper
      dr command "GAME COMMAND"         Send one command and capture the reply
      dr wait ready [--timeout N]       Wait for roundtime to clear
      dr go ROOM_ID [--timeout N]       Run go2 and verify arrival
      dr sequence "CMD" "CMD" ...       Check each step before continuing
      dr inventory [CONTAINER]          Game inventory or Lich container contents
      dr equipment                      Worn combat equipment
      dr items | dr find TEXT           Carried inventory or matching items
      dr exp [SKILL]                    Fresh experience from the game
      dr health --fresh | dr wealth     Fresh health or carried coins
      dr gains [SKILL ...]              Rank gains since Lich's last baseline
      dr hunt [SKILL ...]               Current hunt goals and net mindstate changes
      dr history [SKILL] [--last N]     Recorded training activities
      dr rates SKILL [--last N]         Net mindstates per minute by route
      dr hunts [--last N]               Recorded visits and stop reasons
      dr sales [--last N]               Loot payments, buyers and kiosk markups
      dr watch [--seconds N] [--until SCRIPT] [--lines]
               [--skills "Stealth,First Aid"] [--match TEXT ...]

      Routes, training and offline reports require a local integration.
      Use --cached with items, find or inventory CONTAINER for a saved view.
      Add --json to any command. Only watch streams multiple records.
      Defaults to status on 127.0.0.1:8067. Override the port with DRBRIDGE_PORT.
    TEXT

    def self.run(argv, client: nil, out: $stdout)
      args = argv.dup
      return HELP if args.include?("--help") || args.include?("-h")

      json = args.delete("--json")
      command = args.shift || "status"
      return Reports.run(command, args, json) if %w[history rates hunts sales].include?(command)

      if command == "doctor"
        require_relative "doctor"
        raise Error, "Usage: dr doctor [--json]" unless args.empty?

        report = Doctor.new(client).run
        output = json ? JSON.generate(report) : Doctor.format(report)
        raise Incomplete, output if report[:status] == "fail"

        return output
      end

      client ||= Client.new
      if command == "hunt"
        data = Hunt.summary(client.snapshot, args)
        return json ? JSON.generate(data) : Hunt.render(data)
      end
      if %w[go wait sequence].include?(command)
        data = Workflows.new(client).run(command, args)
        output = json ? JSON.generate(data) : workflow(data)
        raise Incomplete, output unless ["arrived", "already there", "ready", "complete"].include?(data["status"])

        return output
      end
      if %w[items find].include?(command) || (command == "inventory" && args.any?)
        source = args.delete("--cached") ? "cached" : "fresh"
        mode = { "items" => "all", "inventory" => "container", "find" => "find" }.fetch(command)
        words = ["items", mode, source]
        words << args.join(" ") unless args.empty?
        data = client.perform(Request.validate(words))
        return json ? JSON.generate(data) : inventory(data)
      end
      if command == "equipment"
        data = client.perform(Request.validate([command, *args]))
        return json ? JSON.generate(data) : data.fetch("items").join("\n")
      end
      if (command == "wealth" && args.empty?) || (command == "health" && args == ["--fresh"])
        args = [command]
        command = "command"
      end
      if command == "exp"
        args = ["exp", *(args.empty? ? ["all"] : args)]
        command = "command"
      end
      if command == "gains"
        rows = client.snapshot.fetch("skills")
        rows = rows.slice(*Skills.names(rows, args)) unless args.empty?
        raise Error, "No matching skills in Lich" if rows.empty?

        rows = rows.select { |_, v| v["gained"] && (args.any? || !v["gained"].zero?) }
        rows = rows.sort_by { |name, v| [-v["gained"], name] }.to_h
        return JSON.generate(rows) if json
        return "No rank changes since Lich's baseline." if rows.empty?

        return rows.map { |name, v| format("%-22s %+.2f ranks", name, v["gained"]) }.join("\n")
      end
      if command == "watch"
        return Watch.new(client, out, json).run(args)
      elsif %w[command inventory run train routes pause resume stop].include?(command)
        words = command == "inventory" && args.empty? ? %w[command inventory] : [command, *args]
        data = client.perform(Request.validate(words))
        return JSON.generate(data) if json
        return data.fetch("routes").join("\n") if command == "routes"

        if data["action"] == "command"
          lines = data.fetch("lines").dup
          if data["reason"] == "destination_unconfirmed"
            lines << "[Destination unconfirmed. Inspect dr items before retrying.]"
          elsif data["reason"] == "unconfirmed" && words[1].match?(/\A(?:exp|health|wealth|inventory)(?: |$)/i)
            lines << "[Could not verify a complete report.]"
          end
          lines << "[Capture #{data["status"]}. Check Profanity before retrying.]" unless data["status"] == "complete"
          return lines.join("\n")
        end

        return [data["script"], data["route"], data["status"]].compact.join("  |  ")
      end

      unless %w[status location health scripts skills].include?(command) &&
             (args.empty? || command == "skills")
        raise Error, HELP
      end

      state = client.snapshot
      value = command == "status" ? state : state.fetch(command)
      value = value.slice(*Skills.names(value, args)) unless args.empty?

      return JSON.generate(value) if json

      case command
      when "status"
        status(state)
      when "location"
        location(value)
      when "health"
        health(value)
      when "scripts"
        scripts(value)
      when "skills"
        skills(value)
      end
    rescue Unconfirmed => e
      raise unless json

      raise Incomplete, JSON.generate(action: e.action, status: "no_reply", outcome: "unknown",
                                      reason: "delivery_uncertain", error: e.message)
    end

    def self.inventory(data)
      header = [data.fetch("cached") ? "Cached (#{data["age"]}s old)" : "Fresh", data["captured_at"]]
      bag = data["container"]
      header << "#{bag["name"]} ##{bag["id"]}" if bag
      header << "#{bag["space_left"]} free of #{bag["capacity"]}" if bag && bag["space_left"] && bag["capacity"]
      lines = data.fetch("items").map do |item|
        flags = %w[closed locked].select { |key| item[key] }
        where = [item["relation"], item["parent"]].compact.join(" ")
        ["##{item["id"]}", item["description"] || item["name"], where, *flags].join("  ")
      end
      lines << "No items returned." if lines.empty?
      [header.join("  |  "), *lines].join("\n")
    end

    def self.workflow(data)
      if data["steps"]
        steps = data["steps"].map do |step|
          label = [step["outcome"] || "unknown", step["reason"]].compact.join(", ")
          ["> #{step["command"]} (#{label})", *step.fetch("lines")].join("\n")
        end
        count = data["steps"].count { |step| step["status"] == "complete" && step["outcome"] == "success" }
        return [*steps, "#{data["status"]} | #{count}/#{data["total"]} confirmed", data["error"]].compact.join("\n")
      end
      ["#{data["status"]} in #{data["seconds"]}s", location(data["location"]), "Scripts  #{scripts(data["scripts"])}"].join("\n")
    end

    def self.status(state)
      hands = state.fetch("hands")
      [
        "#{state["character"]}  |  #{state["captured_at"]}",
        location(state.fetch("location")),
        health(state.fetch("health")),
        "Cached circle #{state["circle"] || "?"}  TDPs #{state["tdps"] || "?"}  |  #{readiness(state)}",
        ("Active spells  #{Array(state["active_spells"]).join(", ")}" unless Array(state["active_spells"]).empty?),
        "Left #{hands["left"] || "?"}  |  Right #{hands["right"] || "?"}  |  Prepared #{state["prepared_spell"] || "?"}",
        "Scripts  #{scripts(state.fetch("scripts"))}"
      ].compact.join("\n")
    end

    def self.readiness(state)
      flags = %w[stunned webbed dead hidden].select { |key| state[key] }
      [state["posture"] || "posture unknown", *flags, "RT #{state["roundtime"] || "?"}s",
       "Cast RT #{state["cast_roundtime"] || "?"}s"].join("  ")
    end

    def self.location(room)
      counts = Hash.new(0)
      room.fetch("npcs").each { |npc| counts[npc] += 1 }
      npcs = counts.map { |npc, n| n == 1 ? npc : "#{n} × #{npc}" }
      id = room["id"] ? "room #{room["id"]}" : "map ID unknown"
      "#{room["title"]} (#{id})\nNPCs  #{npcs.empty? ? "none" : npcs.join(", ")}"
    end

    def self.health(stats)
      bars = %w[vitality stamina mana spirit concentration].map do |key|
        "#{key.capitalize} #{stats[key].nil? ? "?" : "#{stats[key]}%"}"
      end

      bleeding = { true => "yes", false => "no" }.fetch(stats["bleeding"], "unknown")
      "#{bars.join("  ")}\nBleeding #{bleeding}  |  Encumbrance (cached) #{stats["encumbrance"] || "unknown"}"
    end

    def self.scripts(list)
      return "none" if list.empty?

      list
        .map do |script|
          [script["name"], script["mode"], ("(paused)" if script["paused"])].compact.join(" ")
        end
        .join(", ")
    end

    def self.skills(data)
      return "No skills cached yet." if data.empty?

      lines = data.sort.map do |name, skill|
        format("%-22s %4d  %3d%%   %2d/34", name, skill["rank"], skill["percent"], skill["mindstate"])
      end

      (["Skill                  Rank   Next   Learning"] + lines).join("\n")
    end
  end
end
