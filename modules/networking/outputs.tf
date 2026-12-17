output "private_subnet_ids" {
  description = "List of private subnet IDs"
  value       = aws_subnet.private[*].id
}

output "private_route_table_id" {
  description = "Private route table ID"
  value       = aws_route_table.private.id
}

output "nat_gateway_eip" {
  description = "Fixed outbound IP, on the NAT instance"
  value       = aws_eip.nat_gateway_eip.public_ip
} 