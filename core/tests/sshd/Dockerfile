FROM alpine:3.21
RUN apk add --no-cache openssh-server && ssh-keygen -A \
 && adduser -D tunnel && echo 'tunnel:*' | chpasswd -e && mkdir -p /home/tunnel/.ssh
CMD ["/usr/sbin/sshd", "-D", "-e", "-o", "AllowTcpForwarding=yes", "-o", "PasswordAuthentication=no"]
