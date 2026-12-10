%include "defines.inc"
%include "socket_defines.inc"
%include "header_strings.inc"
%include "macros.inc"

%strcat headers_beginning_str valid_req_str, newline_str
%strcat headers_beginning_str headers_beginning_str, content_type_str
%strlen headers_beginning_len headers_beginning_str

section .bss
%include "structs.inc"

digits_str_buff: resb 10
digits_buffer_len: resq 1

file_size_str_buff: resb MAX_NUM_LEN

mime_type: resq 1

headers_iov: resb Iovec_size*5

file_offset_buff: resq 1

section .rodata
; contains a mime_table array of Extension_link elements
%include "mime_table.inc"

mime_table_len equ ($ - mime_table) / Extension_link_size

index_content_type db "text/html"
index_content_type_len equ $ - index_content_type

index_content_type_iov:
    istruc Iovec
        at .iov_base, dq index_content_type
        at .iov_len, dq index_content_type_len
    iend

headers_beginning db headers_beginning_str

headers_beginning_iov:
    istruc Iovec
        at .iov_base, dq headers_beginning
        at .iov_len, dq headers_beginning_len
    iend

newline db newline_str

newline_iov:
    istruc Iovec
        at .iov_base, dq newline
        at .iov_len, dq newline_len
    iend

content_length db content_length_str

content_length_iov:
    istruc Iovec
        at .iov_base, dq content_length
        at .iov_len, dq content_length_len
    iend

not_found db not_found_str

not_found_iov:
    istruc Iovec
        at .iov_base, dq not_found
        at .iov_len, dq not_found_len
    iend

error_invalid_file db "[ERROR] Resource not found", 10
error_invalid_file_len equ $ - error_invalid_file

error_read_failed db "[ERROR] Unable to read the requested file"
error_read_failed_len equ $ - error_read_failed

error_send db "[ERROR] Failed to send the response", 10
error_send_len equ $ - error_send

timer_extended db "Timer extended", 10
timer_extended_len equ $ - timer_extended

warn_arr_out_of_bounds db "[WARNING] Sent more bytes than the header buffer capacity", 10
warn_arr_out_of_bounds_len equ $ - warn_arr_out_of_bounds

section .data

file_size_iov:
        istruc Iovec
                at .iov_base, dq file_size_str_buff
                at .iov_len, dq 0
        iend


optval_cork dd 1
optval_uncork dd 0

section .text

global handle_res
extern final_path, print, epoll_wait, event_loop, invalid_request, file_extension_offset, stat_buff, \
i_to_s, handle_file, conn_close, reset_timer, res_headers_buff, merge_iov, search_mime

handle_res:             test dword [r13 + Client.flags], READY_FOR_RES
                        jz event_loop

                        test dword [r13 + Client.flags], SENDING_HEADERS
                        jnz send_headers_loop

                        test dword [r13 + Client.flags], SENDING_FILE
                        jnz prep_sendfile_args

                        lea rdi, [final_path]
                        call handle_file
                        cmp rax, 0
                        jl error_404
                        mov qword [r13 + Client.req_file_fd], rax

                        test dword [r13 + Client.flags], REQUESTING_INDEX
                        jnz file_size_str


mime_lookup:            call search_mime
                        cmp rax, -1
                        je invalid_request

                        mov qword [mime_type], rax

file_size_str:          mov edi, dword [stat_buff + Stat.st_size]
                        lea rsi, [file_size_str_buff]
                        mov qword [file_size_iov + Iovec.iov_base], rsi                                                               ; any previous value must be cleared
                        lea rsi, [file_size_iov]
                        call i_to_s

build_headers:          lea rdi, [r13 + Client.res_headers_iov]
                        lea rsi, [headers_beginning_iov]
                        call merge_iov

                        lea rdi, [r13 + Client.res_headers_iov]

                        test dword [r13 + Client.flags], REQUESTING_INDEX
                        jz use_found_mime_type

                        lea rsi, [index_content_type_iov]
                        jmp continue_headers

use_found_mime_type:    mov rsi, qword [mime_type]
                        lea rsi, [rsi + Extension_link.content_type]

continue_headers:       call merge_iov

                        lea rdi, [r13 + Client.res_headers_iov]
                        lea rsi, [newline_iov]
                        call merge_iov

                        lea rdi, [r13 + Client.res_headers_iov]
                        lea rsi, [content_length_iov]
                        call merge_iov

                        lea rdi, [r13 + Client.res_headers_iov]
                        lea rsi, [file_size_iov]
                        call merge_iov

                        lea rdi, [r13 + Client.res_headers_iov]
                        lea rsi, [newline_iov]
                        call merge_iov

                        lea rdi, [r13 + Client.res_headers_iov]
                        lea rsi, [newline_iov]
                        call merge_iov

                        or dword [r13 + Client.flags], SENDING_HEADERS

; cork:                   mov rax, 54
;                         mov rdi, qword [r13 + Client.fd]
;                         mov rsi, IPPROTO_TCP
;                         mov rdx, TCP_CORK
;                         lea r10, [optval_cork]
;                         mov r8, 4
;                         syscall                                                                         ; sys_setsockopt -> sets the TCP_CORK option to 1 where level is IPPROTO_TCP(6) and optname is TCP_CORK(3)

send_headers_loop:      mov rax, 1
                        mov r10, qword [r13 + Client.res_headers_sent]
                        mov rdi, qword [r13 + Client.fd]
                        mov rsi, qword [r13 + Client.res_headers_iov + Iovec.iov_base]
                        add rsi, r10
                        mov rdx, qword [r13 + Client.res_headers_iov + Iovec.iov_len]
                        sub rdx, r10
                        syscall
                        cmp rax, 0
                        jl write_error
                        je eagain                                                       ; 0 bytes sent are treated as eagain, the socket will remain open but the timer won't be extended

                        or dword [r13 + Client.flags], DATA_SENT
                        add r10, rax
                        mov qword [r13 + Client.res_headers_sent], r10
                        cmp r10, qword [r13 + Client.res_headers_iov + Iovec.iov_len]
                        jl send_headers_loop
                        je headers_sent

                        print_literal warn_arr_out_of_bounds, warn_arr_out_of_bounds_len
                        jmp headers_sent

write_error:            cmp rax, -11
                        je eagain

                        jmp res_error

headers_sent:           and dword [r13 + Client.flags], ~SENDING_HEADERS
                        or dword [r13 + Client.flags], SENDING_FILE


prep_sendfile_args:     mov rdi, qword [r13 + Client.fd]
                        mov r10, qword [stat_buff + Stat.st_size]
                        mov rsi, qword [r13 + Client.req_file_fd]
                        lea rdx, [r13 + Client.res_file_sent]

sendfile_loop:          mov rax, 40
                        syscall                                 ; sys_sendfile -> sends r10 bytes from one file to another, starting at rdx
                        cmp rax, 0
                        jl sendfile_error
                        je res_sent
                        
                        or dword [r13 + Client.flags], DATA_SENT
                        jmp sendfile_loop

sendfile_error:         cmp rax, -11
                        je eagain

                        jmp res_error

eagain:                 test dword [r13 + Client.flags], DATA_SENT
                        jz event_loop

                        call reset_timer
                        and dword [r13 + Client.flags], ~DATA_SENT
                        jmp event_loop

; uncork:                 mov rax, 54
;                         mov rsi, IPPROTO_TCP
;                         mov rdx, TCP_CORK
;                         lea r10, [optval_uncork]
;                         mov r8, 4
;                         syscall

res_sent:               mov rdi, r13
                        call conn_close
                        close_file

                        jmp event_loop

error_404:              mov rax, 1
                        mov rdi, qword [r13 + Client.fd]
                        mov rsi, qword [not_found_iov + Iovec.iov_base]
                        mov rdx, qword [not_found_iov + Iovec.iov_len]
                        syscall

                        mov rdi, r13
                        call conn_close
                        jmp event_loop

res_error:              print_literal error_send, error_send_len
                        mov rdi, r13
                        call conn_close
                        close_file
                        jmp event_loop
