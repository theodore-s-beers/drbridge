# frozen_string_literal: true

require "securerandom"
require "socket"

require_relative "request"

module DRBridge
  # A correlated refusal is different from losing the acknowledgement.
  class Refused < Error
  end

  class Unconfirmed < Error
    attr_reader :action

    def initialize(words, detail)
      @action = case words.first
                when "command" then words.drop(1).join(" ")
                when "step" then words.last
                when "travel" then "go2 #{words.last}"
                when "run" then words.take(2).join(" ") # Script arguments may be private.
                else words.join(" ")
                end
      super("#{@action.inspect} may have run. Check game state before retrying. #{detail}")
    end
  end

  class Client
    HOST = "127.0.0.1"
    MAX_LINE = 256 * 1024

    def initialize(port: ENV.fetch("DRBRIDGE_PORT", "8067"), timeout: 7)
      unless /\A\d{1,5}\z/.match?(port.to_s) && port.to_i.between?(1, 65_535)
        raise Error, "DRBRIDGE_PORT must be 1 through 65535"
      end

      @port = port.to_i
      @timeout = timeout
    end

    def snapshot
      connect { |socket| request(socket) }
    end

    def perform(words)
      Request.validate(words)
      connect { |socket| request(socket, words) }
    end

    def watch(lines: false)
      connect do |socket|
        token = send_request(socket, lines ? %w[watch lines] : %w[watch])
        each_reply(socket, token) { |event| yield event }
      end
    end

    private

    def connect(&block)
      Socket.tcp(HOST, @port, connect_timeout: @timeout, &block)
    rescue SystemCallError, SocketError, IOError => e
      raise Error, "Lich at #{HOST}:#{@port} unavailable (#{e.class}). Check the session and port."
    end

    def request(socket, words = nil)
      attempted = false
      token = send_request(socket, words) { attempted = true }
      data = read_reply(socket, token)
      if words
        raise Error, "Unexpected action response" unless data["action"] == words.first
        if %w[command step].include?(words.first) &&
           !(data["lines"].is_a?(Array) && data["status"].is_a?(String))
          raise Error, "Malformed command reply"
        end
      elsif !(data["health"].is_a?(Hash) &&
          data["location"].is_a?(Hash) &&
          data["hands"].is_a?(Hash) &&
          data["skills"].is_a?(Hash) &&
          data["scripts"].is_a?(Array))
        raise Error, "Incomplete DRBridge snapshot"
      end

      data
    rescue Refused
      raise
    rescue Error, SystemCallError, SocketError, IOError => e
      if attempted && words && %w[command step run train travel stop pause resume].include?(words.first)
        raise Unconfirmed.new(words, e.message)
      end

      raise
    end

    def send_request(socket, words)
      token = SecureRandom.hex(16)
      helper = words&.first == "watch" ? "drbridge-watch" : "drbridge"
      request = [";#{helper}", socket.local_address.ip_port, token]
      request << Request.encode(words) if words
      socket.puts("SET_FRONTEND_CAPS script_list")
      yield if block_given? # Even a partial write can reach the helper.
      socket.puts(request.join(" "))
      token
    end

    def read_reply(socket, token)
      each_reply(socket, token) { |data| return data }
    end

    def each_reply(socket, token)
      prefix = "DRBRIDGE/1 #{token} "
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @timeout
      pending = +"".b
      loop do
        remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        unless remaining.positive? && IO.select([socket], nil, nil, remaining)
          raise Error, "No DRBridge reply on port #{@port}. Check the session before retrying."
        end

        chunk = socket.read_nonblock(16_384, exception: false)
        next if chunk == :wait_readable
        raise Error, "Lich closed the connection before replying" unless chunk

        pending << chunk
        while (newline = pending.index("\n"))
          line = pending.slice!(0, newline + 1)
          next unless line.start_with?(prefix)
          raise Error, "DRBridge reply exceeds 256 KiB" if line.bytesize > MAX_LINE

          data = JSON.parse(line.delete_prefix(prefix))
          raise Error, "Invalid DRBridge reply" unless data.is_a?(Hash)

          if data["error"]
            raise Error, data["error"] if data["attempted"]

            raise Refused, data["error"]
          end

          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @timeout
          yield data
        end

        raise Error, "Lich stream line exceeds 256 KiB" if pending.bytesize > MAX_LINE
      end
    rescue JSON::ParserError
      raise Error, "Invalid JSON in DRBridge reply"
    end
  end
end
