module main

import src.resp
import io

struct StringReader {
mut:
	data string
	pos  int
}

fn new_string_reader(data string) &StringReader {
	return &StringReader{
		data: data
		pos:  0
	}
}

fn (mut sr StringReader) read(mut buf []u8) !int {
	if sr.pos >= sr.data.len {
		return io.Eof{}
	}

	remaining := sr.data.len - sr.pos
	to_read := if buf.len < remaining { buf.len } else { remaining }

	for i in 0 .. to_read {
		buf[i] = sr.data[sr.pos + i]
	}

	sr.pos += to_read
	return to_read
}

fn make_reader(data string) &io.BufferedReader {
	sr := new_string_reader(data)
	reader := io.new_buffered_reader(reader: sr)
	return reader
}

fn test_encode_simple_string() {
	result := resp.encode_simple_string('OK')
	assert result == '+OK\r\n'.bytes()
}

fn test_encode_error() {
	result := resp.encode_error('ERR unknown command')
	assert result == '-ERR unknown command\r\n'.bytes()
}

fn test_encode_integer() {
	assert resp.encode_integer(0) == ':0\r\n'.bytes()
	assert resp.encode_integer(123) == ':123\r\n'.bytes()
	assert resp.encode_integer(-456) == ':-456\r\n'.bytes()
}

fn test_encode_bulk_string() {
	result := resp.encode_bulk_string('foobar')
	assert result == '\$6\r\nfoobar\r\n'.bytes()

	empty := resp.encode_bulk_string('')
	assert empty == '\$0\r\n\r\n'.bytes()

	special := resp.encode_bulk_string('foo\r\nbar')
	assert special == '\$8\r\nfoo\r\nbar\r\n'.bytes()

	with_null := resp.encode_bulk_string('foo\x00bar')
	assert with_null == '\$7\r\nfoo\x00bar\r\n'.bytes()
}

fn test_encode_null_bulk() {
	result := resp.encode_null_bulk()
	assert result == '\$-1\r\n'.bytes()
}

fn test_encode_array() {
	result := resp.encode_array(['foo', 'bar'])
	expected := '*2\r\n\$3\r\nfoo\r\n\$3\r\nbar\r\n'.bytes()
	assert result == expected

	empty := resp.encode_array([])
	assert empty == '*0\r\n'.bytes()
}

fn test_encode_null_array() {
	result := resp.encode_null_array()
	assert result == '*-1\r\n'.bytes()
}

fn test_read_multibulk_command() {
	data := '*3\r\n\$3\r\nSET\r\n\$3\r\nkey\r\n\$5\r\nvalue\r\n'
	mut reader := make_reader(data)

	result := resp.read_command(mut reader) or {
		assert false, 'failed to parse: ${err}'
		return
	}

	assert result.len == 3
	assert result[0] == 'SET'
	assert result[1] == 'key'
	assert result[2] == 'value'
}

fn test_read_inline_command() {
	mut reader := make_reader('PING\r\n')
	result := resp.read_command(mut reader) or {
		assert false, 'failed to parse: ${err}'
		return
	}

	assert result.len == 1
	assert result[0] == 'PING'
}

fn test_read_inline_with_args() {
	mut reader := make_reader('SET key value\r\n')
	result := resp.read_command(mut reader) or {
		assert false, 'failed to parse: ${err}'
		return
	}

	assert result.len == 3
	assert result[0] == 'SET'
	assert result[1] == 'key'
	assert result[2] == 'value'
}

fn test_read_inline_with_quotes() {
	mut reader := make_reader('SET key "hello world"\r\n')
	result := resp.read_command(mut reader) or {
		assert false, 'failed to parse: ${err}'
		return
	}

	assert result.len == 3
	assert result[0] == 'SET'
	assert result[1] == 'key'
	assert result[2] == 'hello world'
}

fn test_read_inline_bare_lf() {
	mut reader := make_reader('PING\n')
	result := resp.read_command(mut reader) or {
		assert false, 'failed to parse: ${err}'
		return
	}

	assert result.len == 1
	assert result[0] == 'PING'
}

fn test_read_inline_skip_blank_lines() {
	mut reader := make_reader('\r\nPING\r\n')
	result := resp.read_command(mut reader) or {
		assert false, 'failed to parse: ${err}'
		return
	}

	assert result.len == 1
	assert result[0] == 'PING'
}

fn test_bulk_with_crlf_in_value() {
	data := '*3\r\n\$3\r\nSET\r\n\$3\r\nkey\r\n\$10\r\nval\r\nue\r\nx\r\n'
	mut reader := make_reader(data)

	result := resp.read_command(mut reader) or {
		assert false, 'failed to parse: ${err}'
		return
	}

	assert result.len == 3
	assert result[0] == 'SET'
	assert result[1] == 'key'
	assert result[2] == 'val\r\nue\r\nx'
}

fn test_bulk_with_null_byte() {
	data := '*2\r\n\$3\r\nGET\r\n\$7\r\nkey\x00val\r\n'
	mut reader := make_reader(data)

	result := resp.read_command(mut reader) or {
		assert false, 'failed to parse: ${err}'
		return
	}

	assert result.len == 2
	assert result[0] == 'GET'
	assert result[1] == 'key\x00val'
}

fn test_empty_bulk_string() {
	data := '*2\r\n\$3\r\nSET\r\n\$0\r\n\r\n'
	mut reader := make_reader(data)

	result := resp.read_command(mut reader) or {
		assert false, 'failed to parse: ${err}'
		return
	}

	assert result.len == 2
	assert result[0] == 'SET'
	assert result[1] == ''
}

fn test_pipelined_commands() {
	data := '*1\r\n\$4\r\nPING\r\n*1\r\n\$4\r\nPING\r\n'
	mut reader := make_reader(data)

	result1 := resp.read_command(mut reader) or {
		assert false, 'failed to parse first: ${err}'
		return
	}
	assert result1.len == 1
	assert result1[0] == 'PING'

	result2 := resp.read_command(mut reader) or {
		assert false, 'failed to parse second: ${err}'
		return
	}
	assert result2.len == 1
	assert result2[0] == 'PING'
}

fn test_parse_one_byte_at_a_time() {
	full_data := '*2\r\n\$3\r\nGET\r\n\$3\r\nkey\r\n'

	mut bytes_data := full_data.bytes()
	mut buffer := []u8{}

	for i := 0; i < bytes_data.len; i++ {
		buffer << bytes_data[i]

		mut reader := make_reader(buffer.bytestr())
		result := resp.read_command(mut reader) or { continue }

		if i == bytes_data.len - 1 {
			assert result.len == 2
			assert result[0] == 'GET'
			assert result[1] == 'key'
		}
	}
}

fn test_protocol_error_negative_array_length() {
	data := '*-5\r\n'
	mut reader := make_reader(data)

	resp.read_command(mut reader) or {
		assert err.msg().contains('invalid array length')
		return
	}
	assert false, 'should have failed'
}

fn test_protocol_error_array_too_large() {
	data := '*10000000\r\n'
	mut reader := make_reader(data)

	resp.read_command(mut reader) or {
		assert err.msg().contains('too large')
		return
	}
	assert false, 'should have failed'
}

fn test_protocol_error_bulk_too_large() {
	data := '*1\r\n\$600000000\r\n'
	mut reader := make_reader(data)

	resp.read_command(mut reader) or {
		assert err.msg().contains('too large')
		return
	}
	assert false, 'should have failed'
}

fn test_protocol_error_missing_crlf() {
	data := '*1\r\n\$4\r\nPING'
	mut reader := make_reader(data)

	resp.read_command(mut reader) or { return }
	assert false, 'should have failed'
}

fn test_protocol_error_truncated_frame() {
	data := '*3\r\n\$3\r\nSET\r\n\$3\r\nkey'
	mut reader := make_reader(data)

	resp.read_command(mut reader) or { return }
	assert false, 'should have failed on truncated frame'
}
