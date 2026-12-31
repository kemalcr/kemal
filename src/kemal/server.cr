require "http/server"

class TCPSocket
  # :nodoc:
  # IO::Buffered#peek would block if there is no more input.
  def kemal_input_buffered? : Bool
    !@in_buffer_rem.empty?
  end
end

module Kemal
  # :nodoc:
  class PipelineServer < HTTP::Server
    protected def dispatch(io)
      if io.class == TCPSocket
        super(PipelineIO.new(io.as(TCPSocket)))
      else
        super
      end
    end
  end

  # :nodoc:
  # Let the HTTP processor parse the next buffered request while a flush
  # is runnable. If the handler yields, or the next request is incomplete,
  # the writer can still deliver the previous response independently.
  class PipelineIO < IO
    @socket : TCPSocket
    delegate read, read_byte, peek, skip, remote_address, local_address, closed?, to: @socket
    setter finishing = false

    @dirty = false
    @pending = false
    @wake : Channel(Bool)?
    @lock = Mutex.new

    def initialize(@socket : TCPSocket)
      @socket.sync = false
    end

    def write(slice : Bytes) : Nil
      @dirty = true
      # No other fiber writes until the first pipeline on this connection.
      if @wake
        @lock.synchronize { @socket.write(slice) }
      else
        @socket.write(slice)
      end
    end

    def flush : self
      # RequestProcessor flushes again immediately after Output#close.
      return self unless @dirty
      @dirty = false
      if @finishing && @socket.kemal_input_buffered?
        wake = @wake ||= start_writer
        @lock.synchronize do
          unless @pending
            @pending = true
            wake.send(true)
          end
        end
      elsif @wake
        @lock.synchronize do
          @socket.flush
        end
      else
        @socket.flush
      end
      self
    rescue Channel::ClosedError
      raise IO::Error.new("Connection closed during flush")
    end

    # A single outstanding notification suffices. The socket's existing
    # bounded buffer provides backpressure even if a handler never yields.
    private def start_writer
      wake = Channel(Bool).new(1)
      spawn do
        while wake.receive?
          @lock.synchronize do
            break unless @pending
            @pending = false
            @socket.flush
          end
        end
      rescue IO::Error
        begin
          close
        rescue IO::Error
          # The client may already have disconnected.
        end
      end
      wake
    end

    # Stop the writer before handing the socket to an upgraded protocol.
    def release : TCPSocket
      @lock.synchronize { stop_writer }
      @socket
    end

    def close : Nil
      @lock.synchronize do
        stop_writer
        @socket.close unless @socket.closed?
      end
    end

    private def stop_writer
      @pending = false
      @wake.try &.close
    end
  end
end
