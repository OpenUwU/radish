module resp

import io

const simple_string_prefix = u8(`+`)
const error_prefix = u8(`-`)
const integer_prefix = u8(`:`)
const bulk_string_prefix = u8(`$`)
const array_prefix = u8(`*`)
const crlf = '\r\n'

pub const max_bulk_size = 512 * 1024 * 1024 // 512 MB
pub const max_array_size = 1_000_000
pub const max_inline_size = 64 * 1024 // 64 KB

// protocol_error formats a protocol error message
pub fn protocol_error(msg string) string {
	return 'Protocol error: ${msg}'
}

// encode_simple_string encodes a RESP2 simple string
pub fn encode_simple_string(s string) []u8 {
	mut buf := []u8{cap: s.len + 3}
	buf << simple_string_prefix
	buf << s.bytes()
	buf << crlf.bytes()
	return buf
}

// encode_error encodes a RESP2 error
pub fn encode_error(msg string) []u8 {
	mut buf := []u8{cap: msg.len + 3}
	buf << error_prefix
	buf << msg.bytes()
	buf << crlf.bytes()
	return buf
}

// encode_integer encodes a RESP2 integer
pub fn encode_integer(n i64) []u8 {
	s := n.str()
	mut buf := []u8{cap: s.len + 3}
	buf << integer_prefix
	buf << s.bytes()
	buf << crlf.bytes()
	return buf
}

// encode_bulk_string encodes a RESP2 bulk string
pub fn encode_bulk_string(s string) []u8 {
	len_str := s.len.str()
	mut buf := []u8{cap: s.len + len_str.len + 5}
	buf << bulk_string_prefix
	buf << len_str.bytes()
	buf << crlf.bytes()
	buf << s.bytes()
	buf << crlf.bytes()
	return buf
}

// encode_null_bulk encodes a RESP2 null bulk string
pub fn encode_null_bulk() []u8 {
	return [bulk_string_prefix, u8(`-`), u8(`1`), u8(`\r`), u8(`\n`)]
}

// encode_array encodes a RESP2 array of bulk strings
pub fn encode_array(items []string) []u8 {
	len_str := items.len.str()
	mut buf := []u8{cap: 128}
	buf << array_prefix
	buf << len_str.bytes()
	buf << crlf.bytes()

	for item in items {
		buf << encode_bulk_string(item)
	}
	return buf
}

// encode_null_array encodes a RESP2 null array
pub fn encode_null_array() []u8 {
	return [array_prefix, u8(`-`), u8(`1`), u8(`\r`), u8(`\n`)]
}

// encode_array_nested encodes a RESP2 nested array
pub fn encode_array_nested(items [][]u8) []u8 {
	len_str := items.len.str()
	mut buf := []u8{cap: 128}
	buf << array_prefix
	buf << len_str.bytes()
	buf << crlf.bytes()

	for item in items {
		buf << item
	}
	return buf
}

// read_command reads one complete RESP2 command and returns [command, arg1, arg2, ...]
pub fn read_command(mut r io.BufferedReader) ![]string {
	first_byte := r.read_byte() or {
		if err.msg() == 'none' {
			return error('EOF')
		}
		return err
	}

	match first_byte {
		array_prefix {
			return read_multibulk(mut r)
		}
		else {
			return read_inline(first_byte, mut r)
		}
	}
}

fn read_multibulk(mut r io.BufferedReader) ![]string {
	count := read_integer(mut r)!

	if count < 0 {
		return error(protocol_error('invalid array length'))
	}

	if count > max_array_size {
		return error(protocol_error('array too large'))
	}

	if count == 0 {
		return []string{}
	}

	mut result := []string{cap: int(count)}

	for _ in 0 .. count {
		prefix := r.read_byte()!
		if prefix != bulk_string_prefix {
			return error(protocol_error('expected bulk string in array'))
		}

		len := read_integer(mut r)!

		if len < 0 {
			result << ''
			continue
		}

		if len > max_bulk_size {
			return error(protocol_error('bulk string too large'))
		}

		mut data := []u8{len: int(len)}
		mut total_read := 0
		for total_read < int(len) {
			n := r.read(mut data[total_read..])!
			if n == 0 {
				return error('EOF')
			}
			total_read += n
		}

		cr := r.read_byte()!
		lf := r.read_byte()!
		if cr != `\r` || lf != `\n` {
			return error(protocol_error('expected CRLF after bulk string'))
		}

		result << data.bytestr()
	}

	return result
}

fn read_inline(first_byte u8, mut r io.BufferedReader) ![]string {
	mut line := []u8{cap: 128}

	if first_byte == `\r` || first_byte == `\n` {
		if first_byte == `\r` {
			lf := r.read_byte()!
			if lf != `\n` {
				return error(protocol_error('expected LF after CR'))
			}
		}
		return read_command(mut r)
	}

	line << first_byte

	for {
		if line.len > max_inline_size {
			return error(protocol_error('inline command too long'))
		}

		b := r.read_byte()!

		if b == `\r` {
			lf := r.read_byte()!
			if lf != `\n` {
				return error(protocol_error('expected LF after CR'))
			}
			break
		} else if b == `\n` {
			break
		}

		line << b
	}

	return parse_inline_tokens(line.bytestr())
}

fn parse_inline_tokens(line string) ![]string {
	mut tokens := []string{}
	mut current := []u8{}
	mut in_quote := false
	mut quote_char := u8(0)

	for i := 0; i < line.len; i++ {
		ch := line[i]

		match ch {
			`"`, `'` {
				if !in_quote {
					in_quote = true
					quote_char = ch
				} else if ch == quote_char {
					in_quote = false
					quote_char = 0
				} else {
					current << ch
				}
			}
			` `, `\t` {
				if in_quote {
					current << ch
				} else if current.len > 0 {
					tokens << current.bytestr()
					current.clear()
				}
			}
			else {
				current << ch
			}
		}
	}

	if in_quote {
		return error(protocol_error('unterminated quoted string'))
	}

	if current.len > 0 {
		tokens << current.bytestr()
	}

	return tokens
}

fn read_integer(mut r io.BufferedReader) !i64 {
	mut num_str := []u8{cap: 32}
	mut negative := false

	first := r.read_byte()!
	if first == `-` {
		negative = true
	} else if first >= `0` && first <= `9` {
		num_str << first
	} else {
		return error(protocol_error('invalid integer'))
	}

	for {
		b := r.read_byte()!
		if b == `\r` {
			lf := r.read_byte()!
			if lf != `\n` {
				return error(protocol_error('expected LF after CR'))
			}
			break
		} else if b >= `0` && b <= `9` {
			num_str << b
		} else {
			return error(protocol_error('invalid integer character'))
		}
	}

	if num_str.len == 0 {
		return error(protocol_error('empty integer'))
	}

	num := num_str.bytestr().i64()
	return if negative { -num } else { num }
}
